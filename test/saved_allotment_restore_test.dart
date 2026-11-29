import 'package:flutter_test/flutter_test.dart';
import 'package:hostel_app/models/app_user.dart';
import 'package:hostel_app/models/hostel.dart';
import 'package:hostel_app/models/saved_allotment.dart';
import 'package:hostel_app/services/saved_allotment_service.dart';

/// Giving a saved allotment again: who gets their old room back and, for
/// everyone else, why not. Every saved bed must land in exactly one bucket.
void main() {
  final bh1 = Hostel(id: 'h1', name: 'Bhabha House', code: 'BH-1');
  final gh1 = Hostel(
    id: 'g1',
    name: 'Girls One',
    code: 'GH-1',
    gender: HostelGender.girls,
  );

  Room room(
    String number, {
    int capacity = 3,
    List<String> occupants = const [],
    RoomStatus status = RoomStatus.active,
  }) => Room(
    id: number,
    number: number,
    floor: 1,
    capacity: capacity,
    status: status,
    occupantUids: occupants,
  );

  AppUser student(
    String reg, {
    String? uid,
    bool graduated = false,
    bool active = true,
    String? hostelId,
    String? roomId,
    String gender = 'Male',
    String? course,
  }) => AppUser(
    uid: uid ?? 'u$reg',
    name: 'Student $reg',
    email: '$reg@x.test',
    collegeId: 'c1',
    roleId: 'student',
    status: graduated ? 'graduated' : 'active',
    isActive: active,
    enrollmentNo: reg,
    hostelId: hostelId,
    hostelName: hostelId == null ? null : 'Bhabha House',
    roomId: roomId,
    roomNumber: roomId,
    gender: gender,
    course: course,
  );

  SavedAllotmentEntry entry(
    String reg,
    String roomId, {
    String? uid,
    String hostelId = 'h1',
    String hostelName = 'Bhabha House',
  }) => SavedAllotmentEntry(
    uid: uid ?? 'u$reg',
    name: 'Student $reg',
    regNo: reg,
    hostelId: hostelId,
    hostelName: hostelName,
    roomId: roomId,
    roomNumber: roomId,
  );

  RestorePlan plan(
    List<SavedAllotmentEntry> entries,
    List<AppUser> roster, {
    Map<String, List<Room>>? rooms,
    List<Hostel>? hostels,
    int? Function(AppUser)? policy,
    bool followPolicy = false,
  }) => SavedAllotmentService.planRestore(
    entries: entries,
    roster: roster,
    hostels: hostels ?? [bh1, gh1],
    roomsByHostel:
        rooms ??
        {
          'h1': [room('101'), room('102')],
        },
    requiredCapacityOf: policy,
    followPolicy: followPolicy,
  );

  Map<String, RestoreSkipReason> reasons(RestorePlan p) => {
    for (final s in p.skips) s.entry.regNo!: s.reason,
  };

  test('everyone still here gets the room they were saved in', () {
    final p = plan(
      [entry('1', '101'), entry('2', '101'), entry('3', '102')],
      [student('1'), student('2'), student('3')],
    );
    expect(p.assignments.map((a) => '${a.student.enrollmentNo}→${a.room.id}'), [
      '1→101',
      '2→101',
      '3→102',
    ]);
    expect(p.skips, isEmpty);
  });

  test('a passed-out student is skipped and the bed stays free', () {
    final p = plan(
      [entry('1', '101'), entry('2', '101')],
      [student('1', graduated: true), student('2')],
    );
    expect(p.assignments.map((a) => a.student.enrollmentNo), ['2']);
    expect(reasons(p), {'1': RestoreSkipReason.passedOut});
  });

  test('someone no longer on the roster is skipped', () {
    final p = plan([entry('1', '101')], const []);
    expect(p.assignments, isEmpty);
    expect(reasons(p), {'1': RestoreSkipReason.leftCollege});
  });

  test('a re-imported student is matched by registration number', () {
    final p = plan(
      [entry('7', '101', uid: 'old-uid')],
      [student('7', uid: 'new-uid')],
    );
    expect(p.assignments.single.student.uid, 'new-uid');
  });

  test('a student who kept their room is not allotted twice', () {
    final p = plan(
      [entry('1', '101')],
      [student('1', hostelId: 'h1', roomId: '101')],
    );
    expect(p.assignments, isEmpty);
    expect(reasons(p), {'1': RestoreSkipReason.alreadyThere});
  });

  test('a student already in another room is never moved', () {
    final p = plan(
      [entry('1', '101')],
      [student('1', hostelId: 'h1', roomId: '102')],
    );
    expect(p.assignments, isEmpty);
    expect(reasons(p), {'1': RestoreSkipReason.hasOtherRoom});
  });

  test('a room filled since by someone else only takes what is free', () {
    final p = plan(
      [entry('1', '101'), entry('2', '101')],
      [student('1'), student('2')],
      rooms: {
        'h1': [
          room('101', occupants: ['x', 'y']),
        ],
      },
    );
    expect(p.assignments.map((a) => a.student.enrollmentNo), ['1']);
    expect(reasons(p), {'2': RestoreSkipReason.roomFull});
  });

  test('missing and out-of-service rooms are reported, not attempted', () {
    final p = plan(
      [entry('1', '101'), entry('2', '999')],
      [student('1'), student('2')],
      rooms: {
        'h1': [room('101', status: RoomStatus.maintenance)],
      },
    );
    expect(p.assignments, isEmpty);
    expect(reasons(p), {
      '1': RestoreSkipReason.roomUnavailable,
      '2': RestoreSkipReason.roomGone,
    });
  });

  test('a hostel re-created with a new id is found by name', () {
    final rebuilt = Hostel(id: 'h1-new', name: 'Bhabha House', code: 'BH-1');
    final p = plan(
      [entry('1', '101')],
      [student('1')],
      hostels: [rebuilt],
      rooms: {
        'h1-new': [room('101')],
      },
    );
    expect(p.assignments.single.hostel.id, 'h1-new');
  });

  test('the gender rule still applies', () {
    final p = plan(
      [entry('1', '101', hostelId: 'g1', hostelName: 'Girls One')],
      [student('1')],
      rooms: {
        'g1': [room('101')],
      },
    );
    expect(reasons(p), {'1': RestoreSkipReason.wrongGender});
  });

  group('seating policy', () {
    int? single(AppUser _) => 1;

    test('by default the saved room is given anyway, and flagged', () {
      final p = plan([entry('1', '101')], [student('1')], policy: single);
      expect(p.assignments.single.againstPolicy, isTrue);
      expect(p.assignments.single.requiredCapacity, isNull);
      expect(p.againstPolicy, 1);
    });

    test('when followed, a room of the wrong type is skipped', () {
      final p = plan(
        [entry('1', '101')],
        [student('1')],
        policy: single,
        followPolicy: true,
      );
      expect(p.assignments, isEmpty);
      expect(reasons(p), {'1': RestoreSkipReason.againstPolicy});
    });

    test('when followed, a matching room passes the policy to allot', () {
      final p = plan(
        [entry('1', '101')],
        [student('1')],
        policy: (_) => 3,
        followPolicy: true,
      );
      expect(p.assignments.single.requiredCapacity, 3);
      expect(p.assignments.single.againstPolicy, isFalse);
    });
  });

  test('every saved bed is accounted for exactly once', () {
    final entries = [
      entry('1', '101'),
      entry('2', '101'),
      entry('3', '102'),
      entry('4', '102'),
    ];
    final p = plan(entries, [
      student('1'),
      student('2', graduated: true),
      student('3', hostelId: 'h1', roomId: '102'),
    ]);
    expect(p.assignments.length + p.skips.length, entries.length);
  });

  test('snapshotOf keeps only people holding a room', () {
    final snap = SavedAllotmentService.snapshotOf([
      student('1', hostelId: 'h1', roomId: '101'),
      student('2'),
      AppUser(
        uid: 'admin',
        name: 'Admin',
        email: 'a@x.test',
        collegeId: 'c1',
        isSuperAdmin: true,
        hostelId: 'h1',
        roomId: '101',
      ),
    ]);
    expect(snap.map((e) => e.regNo), ['1']);
  });

  test('a session name makes a safe document id', () {
    expect(SavedAllotment.idFor('2025-26'), '2025-26');
    expect(SavedAllotment.idFor(' 2025/26 '), '2025-26');
  });
}
