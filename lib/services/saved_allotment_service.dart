import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/app_user.dart';
import '../models/hostel.dart';
import '../models/saved_allotment.dart';
import 'allotment_service.dart';
import 'audit_service.dart';
import 'auth_service.dart';
import 'csv_import.dart' show LaneVerdict, runPooled;
import 'stream_cache.dart';

/// Saving the college's current room allotment, and giving it again later.
class SavedAllotmentService {
  SavedAllotmentService._();
  static final SavedAllotmentService instance = SavedAllotmentService._();

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> _saved(String collegeId) =>
      _db.collection('colleges').doc(collegeId).collection('savedAllotments');

  // ------------------------------- reads -------------------------------

  final CachedStreamPool<List<SavedAllotment>> _pool = CachedStreamPool();

  /// Newest session first.
  Stream<List<SavedAllotment>> watchSaved(String collegeId) => _pool.stream(
    collegeId,
    () => _saved(collegeId).snapshots().map(
      (s) =>
          s.docs.map((d) => SavedAllotment.fromMap(d.id, d.data())).toList()
            ..sort((a, b) => b.session.compareTo(a.session)),
    ),
  );

  /// The save for [session], or null when there isn't one yet.
  Future<SavedAllotment?> find(String collegeId, String session) async {
    final snap = await _saved(
      collegeId,
    ).doc(SavedAllotment.idFor(session)).get();
    return snap.exists ? SavedAllotment.fromMap(snap.id, snap.data()!) : null;
  }

  /// Every bed in one save, in hostel then room order.
  Future<List<SavedAllotmentEntry>> entries(
    String collegeId,
    String savedId,
  ) async {
    final snap = await _saved(
      collegeId,
    ).doc(savedId).collection('hostels').get();
    final out = <SavedAllotmentEntry>[
      for (final d in snap.docs)
        for (final e in (d.data()['entries'] as List?) ?? const [])
          if (e is Map)
            SavedAllotmentEntry.fromMap(
              e,
              hostelId: d.id,
              hostelName: d.data()['hostelName'] as String? ?? '',
            ),
    ];
    return out..sort(compareEntries);
  }

  static int compareEntries(SavedAllotmentEntry a, SavedAllotmentEntry b) {
    var by = Hostel.compareLabels(a.hostelName, b.hostelName);
    if (by != 0) return by;
    by = Hostel.compareLabels(a.roomNumber, b.roomNumber);
    if (by != 0) return by;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }

  // ------------------------------- saving ------------------------------

  /// The beds [users] hold right now. Anyone without a room is left out.
  static List<SavedAllotmentEntry> snapshotOf(Iterable<AppUser> users) => [
    for (final u in users)
      if (u.isAllotted && !u.isSuperAdmin)
        SavedAllotmentEntry(
          uid: u.uid,
          name: u.name,
          regNo: u.enrollmentNo,
          hostelId: u.hostelId!,
          hostelName: u.hostelName ?? '',
          roomId: u.roomId!,
          roomNumber: u.roomNumber ?? u.roomId!,
        ),
  ]..sort(compareEntries);

  /// Saves who is in which room right now, under [session]. Replaces any
  /// earlier save for that session.
  ///
  /// Refuses when nobody holds a room: the likeliest way to get there is
  /// pressing Save just after a promotion, and writing that over a good copy
  /// would destroy the one thing it exists to keep.
  Future<int> save({
    required String collegeId,
    required String session,
    required AppUser actor,
  }) async {
    // Only the allotted, not the whole roster — the same query, and index,
    // that "Empty all rooms" uses.
    final snap = await _db
        .collection('users')
        .where('collegeId', isEqualTo: collegeId)
        .where('hostelId', isNull: false)
        .get();
    final all = snapshotOf(
      snap.docs.map((d) => AppUser.fromMap(d.id, d.data())),
    );
    if (all.isEmpty) {
      throw AllotmentFailure(
        'Nobody has a room right now, so there is nothing to save. Any '
        'earlier save has been left as it was.',
      );
    }

    final byHostel = <String, List<SavedAllotmentEntry>>{};
    for (final e in all) {
      byHostel.putIfAbsent(e.hostelId, () => []).add(e);
    }

    final ref = _saved(collegeId).doc(SavedAllotment.idFor(session));
    final old = await ref.collection('hostels').get();

    // One batch, so a save is either wholly the new one or wholly the old one.
    final batch = _db.batch();
    for (final d in old.docs) {
      if (!byHostel.containsKey(d.id)) batch.delete(d.reference);
    }
    for (final h in byHostel.entries) {
      batch.set(ref.collection('hostels').doc(h.key), {
        'hostelName': h.value.first.hostelName,
        'entries': [for (final e in h.value) e.toMap()],
      });
    }
    batch.set(ref, {
      'session': session,
      'studentCount': all.length,
      'hostels': [
        for (final h in byHostel.entries)
          SavedHostelSummary(
            id: h.key,
            name: h.value.first.hostelName,
            count: h.value.length,
          ).toMap(),
      ],
      'savedByUid': actor.uid,
      'savedByName': actor.name,
      'savedAt': FieldValue.serverTimestamp(),
    });
    await batch.commit();

    await AuditService.instance.record(
      collegeId: collegeId,
      actor: actor,
      action: 'allotment.save',
      summary: 'Saved the $session room allotment: ${all.length} student(s)',
      targetLabel: session,
    );
    return all.length;
  }

  // ------------------------------ restoring ----------------------------

  /// Works out what giving [entries] again would do, without writing
  /// anything. Every saved bed ends up in exactly one of the plan's lists, so
  /// nobody drops out unexplained.
  ///
  /// A bed is only ever given to the person it was saved for. Someone who has
  /// since been put in another room is left where they are — this allots, it
  /// never moves — and someone who has passed out is skipped along with their
  /// bed, which stays free.
  ///
  /// [requiredCapacityOf] is the seating policy for this session. With
  /// [followPolicy] a saved room of the wrong type is skipped; without it the
  /// student gets the saved room anyway and the assignment is flagged.
  static RestorePlan planRestore({
    required Iterable<SavedAllotmentEntry> entries,
    required Iterable<AppUser> roster,
    required Iterable<Hostel> hostels,
    required Map<String, List<Room>> roomsByHostel,
    int? Function(AppUser student)? requiredCapacityOf,
    bool followPolicy = false,
  }) {
    final byUid = <String, AppUser>{};
    final byReg = <String, AppUser>{};
    String regKey(String? v) => v?.trim().toLowerCase() ?? '';
    for (final u in roster) {
      if (u.isSuperAdmin) continue;
      byUid[u.uid] = u;
      final reg = regKey(u.enrollmentNo);
      if (reg.isNotEmpty) byReg[reg] = u;
    }

    final claimed = <String>{};
    final free = <String, int>{};
    final assignments = <RestoreAssignment>[];
    final skips = <RestoreSkip>[];

    for (final entry in entries.toList()..sort(compareEntries)) {
      void skip(RestoreSkipReason reason, [String? detail]) =>
          skips.add(RestoreSkip(entry, reason, detail));

      final student = byUid[entry.uid] ?? byReg[regKey(entry.regNo)];
      if (student == null || !claimed.add(student.uid)) {
        skip(RestoreSkipReason.leftCollege);
        continue;
      }
      if (student.isGraduated) {
        skip(RestoreSkipReason.passedOut);
        continue;
      }
      if (!student.isActive) {
        skip(RestoreSkipReason.deactivated);
        continue;
      }

      final hostel = findHostel(entry, hostels);
      if (student.isAllotted) {
        if (student.hostelId == hostel?.id && student.roomId == entry.roomId) {
          skip(RestoreSkipReason.alreadyThere);
        } else {
          skip(RestoreSkipReason.hasOtherRoom, student.roomLabel);
        }
        continue;
      }
      if (hostel == null) {
        skip(RestoreSkipReason.roomGone, 'the hostel no longer exists');
        continue;
      }

      Room? room;
      for (final r in roomsByHostel[hostel.id] ?? const <Room>[]) {
        if (r.id == entry.roomId) {
          room = r;
          break;
        }
      }
      if (room == null) {
        skip(RestoreSkipReason.roomGone);
        continue;
      }
      if (room.status != RoomStatus.active) {
        skip(RestoreSkipReason.roomUnavailable, room.status.label);
        continue;
      }
      if (!AllotmentService.genderAllows(hostel.gender, student.gender)) {
        skip(RestoreSkipReason.wrongGender);
        continue;
      }

      final required = requiredCapacityOf?.call(student);
      final againstPolicy = required != null && required != room.capacity;
      if (againstPolicy && followPolicy) {
        skip(
          RestoreSkipReason.againstPolicy,
          'saved room holds ${room.capacity}, entitled to $required',
        );
        continue;
      }

      final key = '${hostel.id}/${room.id}';
      final left = free[key] ?? room.free;
      if (left <= 0) {
        skip(RestoreSkipReason.roomFull);
        continue;
      }
      free[key] = left - 1;
      assignments.add(
        RestoreAssignment(
          student: student,
          hostel: hostel,
          room: room,
          requiredCapacity: followPolicy ? required : null,
          againstPolicy: againstPolicy,
        ),
      );
    }

    return RestorePlan(assignments: assignments, skips: skips);
  }

  /// By id, then by name: a block that was deleted and added again has a new
  /// id but is the same building to the office.
  static Hostel? findHostel(
    SavedAllotmentEntry entry,
    Iterable<Hostel> hostels,
  ) {
    for (final h in hostels) {
      if (h.id == entry.hostelId) return h;
    }
    final name = entry.hostelName.trim().toLowerCase();
    if (name.isEmpty) return null;
    for (final h in hostels) {
      if (h.name.trim().toLowerCase() == name) return h;
    }
    return null;
  }

  /// Carries a plan out, one [AllotmentService.allot] transaction per bed, so
  /// a bed taken a moment ago is refused rather than double-booked. Rooms run
  /// a few at a time and the people sharing a room one after another, as in
  /// auto-allot.
  ///
  /// Safe to run again after a stop or a failure: whoever already got their
  /// bed shows up as "already in that room" in the next plan.
  Future<AutoAllotOutcome> restore({
    required String collegeId,
    required String session,
    required List<RestoreAssignment> assignments,
    required AppUser actor,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
    int lanes = 4,
  }) async {
    final byRoom = <String, List<RestoreAssignment>>{};
    for (final a in assignments) {
      byRoom.putIfAbsent('${a.hostel.id}/${a.room.id}', () => []).add(a);
    }

    var done = 0;
    var allotted = 0;
    var stopped = false;
    var outOfQuota = false;
    final failures = <String>[];
    bool cancelled() => outOfQuota || (isCancelled?.call() ?? false);

    await runPooled<List<RestoreAssignment>>(
      items: byRoom.values.toList(),
      lanes: lanes,
      isCancelled: cancelled,
      onStopped: () => stopped = true,
      task: (room, _) async {
        for (final a in room) {
          if (cancelled()) {
            stopped = true;
            break;
          }
          try {
            await AllotmentService.instance.allot(
              collegeId: collegeId,
              student: a.student,
              hostel: a.hostel,
              room: a.room,
              requiredCapacity: a.requiredCapacity,
            );
            allotted++;
          } catch (e) {
            // Past the daily free quota every further bed fails the same way,
            // so stop instead of listing thousands of identical refusals.
            if (e is FirebaseException && e.code == 'resource-exhausted') {
              if (!outOfQuota) {
                failures.add(
                  'Firebase\'s daily free quota is used up. Run this again '
                  'after it resets to allot the rest.',
                );
              }
              outOfQuota = true;
              stopped = true;
              break;
            }
            failures.add(
              '${a.student.name} → room ${a.room.number}: '
              '${e is AllotmentFailure ? e.message : AuthService.describeError(e)}',
            );
          }
          done++;
          onProgress?.call(done, assignments.length);
        }
        return LaneVerdict.ok;
      },
    );

    if (allotted > 0) {
      await AuditService.instance.record(
        collegeId: collegeId,
        actor: actor,
        action: 'allotment.restore',
        summary:
            'Allotted $allotted student(s) their $session rooms again'
            '${failures.isEmpty ? '' : ', ${failures.length} refused'}'
            '${stopped ? ' (stopped early)' : ''}',
        targetLabel: session,
      );
    }

    return AutoAllotOutcome(
      allotted: allotted,
      failures: failures,
      stoppedEarly: stopped,
    );
  }
}

/// Why a saved bed isn't being given again. The order is the order they're
/// listed on screen.
enum RestoreSkipReason {
  passedOut('Passed out'),
  leftCollege('No longer on the roster'),
  deactivated('Account deactivated'),
  alreadyThere('Already in that room'),
  hasOtherRoom('Already has a different room'),
  roomFull('Room is now full'),
  roomGone('Room no longer exists'),
  roomUnavailable('Room is under maintenance or reserved'),
  wrongGender('Hostel is no longer open to their gender'),
  againstPolicy('Seating policy gives a different room type');

  final String label;
  const RestoreSkipReason(this.label);
}

class RestoreSkip {
  final SavedAllotmentEntry entry;
  final RestoreSkipReason reason;
  final String? detail;

  const RestoreSkip(this.entry, this.reason, [this.detail]);
}

class RestoreAssignment {
  final AppUser student;
  final Hostel hostel;
  final Room room;

  /// Passed to [AllotmentService.allot]; null when the policy isn't being
  /// enforced.
  final int? requiredCapacity;

  /// The saved room isn't the type this session's policy entitles them to.
  final bool againstPolicy;

  const RestoreAssignment({
    required this.student,
    required this.hostel,
    required this.room,
    this.requiredCapacity,
    this.againstPolicy = false,
  });
}

class RestorePlan {
  final List<RestoreAssignment> assignments;
  final List<RestoreSkip> skips;

  const RestorePlan({required this.assignments, required this.skips});

  int get againstPolicy => assignments.where((a) => a.againstPolicy).length;

  /// The skips grouped by reason, in [RestoreSkipReason] order, leaving out
  /// reasons that didn't happen.
  Map<RestoreSkipReason, List<RestoreSkip>> get skipsByReason => {
    for (final reason in RestoreSkipReason.values)
      if (skips.any((s) => s.reason == reason))
        reason: skips.where((s) => s.reason == reason).toList(),
  };
}
