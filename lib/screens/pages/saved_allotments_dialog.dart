import 'package:flutter/material.dart';

import '../../core/hostel_codes.dart';
import '../../core/theme.dart';
import '../../models/app_user.dart';
import '../../models/college_settings.dart';
import '../../models/enrollment.dart';
import '../../models/hostel.dart';
import '../../models/saved_allotment.dart';
import '../../services/allotment_service.dart';
import '../../services/auth_service.dart';
import '../../services/data_service.dart';
import '../../services/enrollment_service.dart';
import '../../services/hostel_service.dart';
import '../../services/saved_allotment_service.dart';
import '../../utils/enrollment_helpers.dart';

/// Saved room allotments: the list, who was where in each, and giving those
/// rooms again to the students still at the college.
///
/// Everything comes in through the constructor — a dialog sits above
/// SessionScope, so `Session.of` would throw in here. See
/// `test/room_detail_dialog_test.dart`.
class SavedAllotmentsDialog extends StatefulWidget {
  final String collegeId;
  final AppUser actor;

  /// `settings.session.current` — new allotments are recorded against it.
  final String? liveSession;
  final CollegeSettings settings;
  final List<Hostel> hostels;

  /// Whether this person may give rooms again (and not just look).
  final bool canRestore;

  const SavedAllotmentsDialog({
    super.key,
    required this.collegeId,
    required this.actor,
    required this.liveSession,
    required this.settings,
    required this.hostels,
    required this.canRestore,
  });

  @override
  State<SavedAllotmentsDialog> createState() => _SavedAllotmentsDialogState();
}

enum _Step { list, view, loading, plan, running, done }

class _SavedAllotmentsDialogState extends State<SavedAllotmentsDialog> {
  _Step _step = _Step.list;
  SavedAllotment? _open;
  String? _error;

  // view
  List<SavedAllotmentEntry> _entries = const [];
  final _search = TextEditingController();
  String _query = '';

  // plan
  List<AppUser> _roster = const [];
  Map<String, List<Room>> _rooms = const {};
  Map<String, Enrollment> _enrollments = const {};
  bool _followPolicy = false;
  RestorePlan? _plan;

  // run
  int _done = 0;
  int _total = 0;
  bool _stopRequested = false;
  AutoAllotOutcome? _outcome;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _back() => setState(() {
    _step = _Step.list;
    _open = null;
    _error = null;
    _plan = null;
    _entries = const [];
    _query = '';
    _search.clear();
  });

  Future<void> _view(SavedAllotment saved) async {
    setState(() {
      _open = saved;
      _step = _Step.loading;
      _error = null;
    });
    try {
      final entries = await SavedAllotmentService.instance.entries(
        widget.collegeId,
        saved.id,
      );
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _step = _Step.view;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = AuthService.describeError(e);
        _step = _Step.view;
      });
    }
  }

  /// Loads what the plan needs: the saved beds, today's students, the rooms
  /// they were in, and this session's records for the seating policy.
  Future<void> _prepare(SavedAllotment saved) async {
    setState(() {
      _open = saved;
      _step = _Step.loading;
      _error = null;
    });
    try {
      final entries = await SavedAllotmentService.instance.entries(
        widget.collegeId,
        saved.id,
      );
      // The pooled roster other pages already hold, so this is usually free.
      final roster = await DataService.instance
          .watchUsers(widget.collegeId)
          .first
          .timeout(const Duration(seconds: 90));

      final hostelIds = <String>{
        for (final e in entries)
          if (SavedAllotmentService.findHostel(e, widget.hostels) case final h?)
            h.id,
      };
      final rooms = <String, List<Room>>{};
      for (final id in hostelIds) {
        rooms[id] = await HostelService.instance.roomsOnce(
          widget.collegeId,
          id,
        );
      }

      final live = widget.liveSession;
      final roll = live == null
          ? const <Enrollment>[]
          : await EnrollmentService.instance
                .watchRoster(widget.collegeId, live)
                .first
                .timeout(const Duration(seconds: 90));

      if (!mounted) return;
      setState(() {
        _entries = entries;
        _roster = roster;
        _rooms = rooms;
        _enrollments = {for (final e in roll) e.uid: e};
        _replan();
        _step = _Step.plan;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = AuthService.describeError(e);
        _step = _Step.plan;
      });
    }
  }

  void _replan() {
    _plan = SavedAllotmentService.planRestore(
      entries: _entries,
      roster: _roster,
      hostels: widget.hostels,
      roomsByHostel: _rooms,
      requiredCapacityOf: (u) => entitledRoomCapacity(
        settings: widget.settings,
        course: u.course,
        year: _enrollments[u.uid]?.year,
        singleRoomEligible: u.singleRoomEligible,
      ),
      followPolicy: _followPolicy,
    );
  }

  Future<void> _run(RestorePlan plan) async {
    setState(() {
      _step = _Step.running;
      _done = 0;
      _total = plan.assignments.length;
      _stopRequested = false;
    });
    try {
      final outcome = await SavedAllotmentService.instance.restore(
        collegeId: widget.collegeId,
        session: _open!.session,
        assignments: plan.assignments,
        actor: widget.actor,
        onProgress: (done, total) {
          if (mounted) setState(() => _done = done);
        },
        isCancelled: () => _stopRequested,
      );
      if (!mounted) return;
      setState(() {
        _outcome = outcome;
        _step = _Step.done;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = AuthService.describeError(e);
        _step = _Step.done;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = _open;
    return PopScope(
      canPop: _step != _Step.running,
      child: AlertDialog(
        title: Text(switch (_step) {
          _Step.list => 'Saved allotments',
          _Step.view => '${saved?.session} allotment',
          _Step.loading => 'Loading…',
          _Step.plan => 'Allot ${saved?.session} rooms again',
          _Step.running => 'Allotting…',
          _Step.done => 'Finished',
        }),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640, minWidth: 440),
          child: switch (_step) {
            _Step.list => _listBody(),
            _Step.view => _viewBody(),
            _Step.loading => const Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Center(child: CircularProgressIndicator()),
            ),
            _Step.plan => SingleChildScrollView(child: _planBody()),
            _Step.running => _runningBody(),
            _Step.done => SingleChildScrollView(child: _doneBody()),
          },
        ),
        actions: _actions(),
      ),
    );
  }

  List<Widget> _actions() {
    final close = TextButton(
      onPressed: () => Navigator.pop(context, false),
      child: const Text('Close'),
    );
    final back = TextButton(onPressed: _back, child: const Text('Back'));
    switch (_step) {
      case _Step.list:
        return [close];
      case _Step.view:
        return [
          back,
          if (widget.canRestore && _open != null)
            FilledButton.icon(
              onPressed: () => _prepare(_open!),
              icon: const Icon(Icons.replay_rounded, size: 18),
              label: const Text('Allot these rooms again'),
            ),
        ];
      case _Step.loading:
        return [back];
      case _Step.plan:
        final n = _plan?.assignments.length ?? 0;
        return [
          back,
          FilledButton.icon(
            onPressed: n == 0 ? null : () => _run(_plan!),
            icon: const Icon(Icons.bolt_rounded, size: 18),
            label: Text(
              n == 0 ? 'Allot' : 'Allot $n student${n == 1 ? '' : 's'}',
            ),
          ),
        ];
      case _Step.running:
        return [
          TextButton(
            onPressed: _stopRequested
                ? null
                : () => setState(() => _stopRequested = true),
            child: Text(_stopRequested ? 'Stopping…' : 'Stop'),
          ),
        ];
      case _Step.done:
        return [
          back,
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, (_outcome?.allotted ?? 0) > 0),
            child: const Text('Close'),
          ),
        ];
    }
  }

  // ------------------------------------------------------------ list step

  Widget _listBody() => StreamBuilder<List<SavedAllotment>>(
    stream: SavedAllotmentService.instance.watchSaved(widget.collegeId),
    builder: (context, snap) {
      if (snap.hasError) {
        return Text(
          AuthService.describeError(snap.error!),
          style: TextStyle(color: AppColors.danger),
        );
      }
      if (!snap.hasData) {
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 30),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      final saves = snap.data!;
      if (saves.isEmpty) {
        return Text(
          'Nothing saved yet. Use "Save current allotment" on Hostels & '
          'Rooms before promotion to keep a copy of who is in which room.',
          style: TextStyle(color: AppColors.textMuted, height: 1.45),
        );
      }
      return ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final s in saves)
                _SavedTile(
                  saved: s,
                  isLive: s.session == widget.liveSession,
                  canRestore: widget.canRestore,
                  onView: () => _view(s),
                  onRestore: () => _prepare(s),
                ),
            ],
          ),
        ),
      );
    },
  );

  // ------------------------------------------------------------ view step

  Widget _viewBody() {
    if (_error != null) {
      return Text(_error!, style: TextStyle(color: AppColors.danger));
    }
    final q = _query.trim().toLowerCase();
    final shown = q.isEmpty
        ? _entries
        : _entries
              .where(
                (e) =>
                    e.name.toLowerCase().contains(q) ||
                    (e.regNo ?? '').toLowerCase().contains(q) ||
                    e.roomNumber.toLowerCase().contains(q) ||
                    _hostelText(e).toLowerCase().contains(q),
              )
              .toList();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${_entries.length} student${_entries.length == 1 ? '' : 's'} '
          'in rooms when this was saved.',
          style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _search,
          onChanged: (v) => setState(() => _query = v),
          decoration: const InputDecoration(
            hintText: 'Search name, registration no., hostel or room',
            prefixIcon: Icon(Icons.search_rounded),
            isDense: true,
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 360,
          child: shown.isEmpty
              ? Center(
                  child: Text(
                    'Nobody matches.',
                    style: TextStyle(color: AppColors.textMuted),
                  ),
                )
              : ListView.builder(
                  itemCount: shown.length,
                  itemBuilder: (context, i) {
                    final e = shown[i];
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 130,
                            child: Text(
                              '${_hostelText(e)} · ${e.roomNumber}',
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              '${e.name}'
                              '${e.regNo == null ? '' : '  (${e.regNo})'}',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  /// The hostel's code as it is today, or the name it was saved under.
  String _hostelText(SavedAllotmentEntry e) =>
      SavedAllotmentService.findHostel(e, widget.hostels)?.label ??
      e.hostelName;

  // ------------------------------------------------------------ plan step

  Widget _planBody() {
    if (_error != null) {
      return Text(_error!, style: TextStyle(color: AppColors.danger));
    }
    final plan = _plan;
    if (plan == null) return const SizedBox.shrink();
    final n = plan.assignments.length;
    final live = widget.liveSession;
    final saved = _open!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Gives each student still at the college the room they had in '
          '${saved.session}. Students who passed out are skipped and their '
          'beds stay free. Nobody who already has a room is moved.',
          style: TextStyle(
            fontSize: 12.5,
            height: 1.45,
            color: AppColors.textMuted,
          ),
        ),
        const SizedBox(height: 12),
        _Note(
          n == 0
              ? 'Nobody can be given their saved room right now.'
              : '$n student${n == 1 ? '' : 's'} will get their '
                    '${saved.session} room back.',
          n == 0 ? AppColors.warning : AppColors.success,
        ),
        if (live == null)
          _Note(
            'No current session is set in System Settings, so these rooms '
            'won\'t be recorded against a session.',
            AppColors.warning,
          )
        else if (live == saved.session)
          _Note(
            'The current session is still $live. If you have just promoted, '
            'switch System Settings to the new session first, or these rooms '
            'are recorded against $live.',
            AppColors.warning,
          )
        else
          _Note('Rooms are recorded against $live.', AppColors.info),
        for (final e in plan.skipsByReason.entries)
          _SkipGroup(reason: e.key, skips: e.value, hostelText: _hostelText),
        if (plan.againstPolicy > 0 ||
            plan.skips.any((s) => s.reason == RestoreSkipReason.againstPolicy))
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: _followPolicy,
            onChanged: (v) => setState(() {
              _followPolicy = v;
              _replan();
            }),
            title: const Text('Follow the seating policy'),
            subtitle: Text(
              _followPolicy
                  ? 'Students whose saved room is not the type the policy '
                        'gives them this year are skipped.'
                  : '${plan.againstPolicy} saved room'
                        '${plan.againstPolicy == 1 ? ' is' : 's are'} not the '
                        'type the policy gives this year. They get it anyway. '
                        'Turn this on to skip them.',
            ),
          ),
        if (n > 100)
          Text(
            'A large run can take a few minutes. Keep this window open.',
            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
      ],
    );
  }

  // --------------------------------------------------------- running step

  Widget _runningBody() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        '$_done of $_total',
        style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 12),
      ClipRRect(
        borderRadius: BorderRadius.circular(5),
        child: LinearProgressIndicator(
          value: _total == 0 ? null : _done / _total,
          minHeight: 8,
          backgroundColor: AppColors.border,
        ),
      ),
      const SizedBox(height: 12),
      Text(
        _stopRequested
            ? 'Finishing the beds already in progress, then stopping.'
            : 'Please leave this window open until it finishes.',
        style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
      ),
    ],
  );

  // ------------------------------------------------------------ done step

  Widget _doneBody() {
    final outcome = _outcome;
    if (outcome == null) {
      return Text(
        _error ?? 'Something went wrong.',
        style: TextStyle(color: AppColors.danger),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _Note(
          '${outcome.allotted} student${outcome.allotted == 1 ? '' : 's'} '
          'allotted.',
          AppColors.success,
        ),
        if (outcome.stoppedEarly)
          _Note(
            'Stopped early. Running it again picks up whoever is still '
            'waiting.',
            AppColors.warning,
          ),
        if (outcome.failures.isNotEmpty) ...[
          Text(
            'Not allotted (${outcome.failures.length}):',
            style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final f in outcome.failures)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        f,
                        style: TextStyle(fontSize: 12, color: AppColors.danger),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _SavedTile extends StatelessWidget {
  final SavedAllotment saved;
  final bool isLive;
  final bool canRestore;
  final VoidCallback onView;
  final VoidCallback onRestore;

  const _SavedTile({
    required this.saved,
    required this.isLive,
    required this.canRestore,
    required this.onView,
    required this.onRestore,
  });

  @override
  Widget build(BuildContext context) {
    final when = saved.savedAt;
    final hostels = [...saved.hostels]
      ..sort((a, b) => Hostel.compareLabels(a.name, b.name));
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                saved.session,
                style: const TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (isLive) ...[
                const SizedBox(width: 8),
                StatusPill(
                  'Current session',
                  AppColors.primary,
                  AppColors.primarySoft,
                ),
              ],
              const Spacer(),
              Text(
                '${saved.studentCount} students',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            [
              if (when != null) 'Saved ${when.day}/${when.month}/${when.year}',
              if (saved.savedByName.isNotEmpty) 'by ${saved.savedByName}',
            ].join(' '),
            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
          if (hostels.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              hostels
                  .map(
                    (h) =>
                        '${HostelCodes.of(h.name, id: h.id) ?? h.name} '
                        '${h.count}',
                  )
                  .join(' · '),
              style: TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: onView,
                icon: const Icon(Icons.list_alt_rounded, size: 17),
                label: const Text('View'),
              ),
              if (canRestore) ...[
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: onRestore,
                  icon: const Icon(Icons.replay_rounded, size: 17),
                  label: const Text('Allot these rooms again'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _SkipGroup extends StatelessWidget {
  final RestoreSkipReason reason;
  final List<RestoreSkip> skips;
  final String Function(SavedAllotmentEntry) hostelText;

  const _SkipGroup({
    required this.reason,
    required this.skips,
    required this.hostelText,
  });

  @override
  Widget build(BuildContext context) {
    final quiet =
        reason == RestoreSkipReason.passedOut ||
        reason == RestoreSkipReason.alreadyThere ||
        reason == RestoreSkipReason.leftCollege;
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        dense: true,
        title: Text(
          '${reason.label}: ${skips.length} skipped',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: quiet ? AppColors.textMuted : AppColors.warning,
          ),
        ),
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 180),
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final s in skips)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(
                      '${s.entry.name}'
                      '${s.entry.regNo == null ? '' : ' (${s.entry.regNo})'} '
                      '— ${hostelText(s.entry)} ${s.entry.roomNumber}'
                      '${s.detail == null ? '' : ' · ${s.detail}'}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  final String text;
  final Color color;
  const _Note(this.text, this.color);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 13,
        height: 1.4,
        fontWeight: FontWeight.w600,
        color: color,
      ),
    ),
  );
}
