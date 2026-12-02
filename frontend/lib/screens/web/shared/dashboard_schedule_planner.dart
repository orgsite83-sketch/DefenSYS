import 'package:defensys/theme/program_colors.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../config/api_config.dart';
import '../../../models/defense_workflow_labels.dart';
import '../../../services/network/authenticated_client.dart';
import '../../../theme/defensys_tokens.dart';
import '../../../widgets/shadcn/defensys_shadcn_scope.dart';
import '../../../widgets/defense/re_demo_session.dart';

/// Shared dashboard calendar, with optional permission-scoped team records.
class DashboardSchedulePlanner extends ConsumerStatefulWidget {
  const DashboardSchedulePlanner({
    super.key,
    required this.workspace,
    this.refreshToken,
    this.providedSessions,
    this.loading = false,
    this.errorMessage,
    this.includeReDemos = false,
    this.onRetry,
    this.onOpenTeam,
    this.padding = const EdgeInsets.fromLTRB(16, 14, 16, 18),
    this.description =
        'Shared calendar · Check room and time before scheduling.',
  });

  final String workspace;
  final Object? refreshToken;
  final List<Map<String, dynamic>>? providedSessions;
  final bool loading;
  final bool includeReDemos;
  final String? errorMessage;
  final VoidCallback? onRetry;
  final void Function(int teamId, String stageLabel)? onOpenTeam;
  final String description;
  final EdgeInsetsGeometry padding;

  bool get isPersonal => providedSessions != null;

  @override
  ConsumerState<DashboardSchedulePlanner> createState() =>
      _DashboardSchedulePlannerState();
}

class _DashboardSchedulePlannerState
    extends ConsumerState<DashboardSchedulePlanner> {
  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  Color get _pit => ProgramColors.of(context, scope: 'pit').text;
  Color get _capstone => ProgramColors.of(context, scope: 'capstone').text;

  late DateTime _focusDay;
  bool _monthView = false;
  bool _loading = true;
  String? _error;
  String? _demoError;
  List<Map<String, dynamic>> _sessions = const [];
  List<Map<String, dynamic>> _demoSessions = const [];
  int _requestVersion = 0;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _focusDay = DateTime(now.year, now.month, now.day);
    if (widget.isPersonal) {
      _readProvidedSessions();
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
  }

  @override
  void didUpdateWidget(covariant DashboardSchedulePlanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPersonal) {
      _readProvidedSessions();
      if (oldWidget.refreshToken != widget.refreshToken) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _load());
      }
      return;
    }
    if (oldWidget.refreshToken != widget.refreshToken ||
        oldWidget.workspace != widget.workspace ||
        oldWidget.isPersonal) {
      _load();
    }
  }

  void _readProvidedSessions() {
    _sessions = [...?widget.providedSessions, ..._demoSessions];
    _loading = widget.loading;
    _error = widget.errorMessage;
  }

  DateTime get _periodStart {
    if (!_monthView) {
      return _focusDay.subtract(Duration(days: _focusDay.weekday - 1));
    }
    final first = DateTime(_focusDay.year, _focusDay.month);
    return first.subtract(Duration(days: first.weekday - 1));
  }

  DateTime get _periodEnd {
    if (!_monthView) return _periodStart.add(const Duration(days: 6));
    final last = DateTime(_focusDay.year, _focusDay.month + 1, 0);
    return last.add(Duration(days: 7 - last.weekday));
  }

  String _iso(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  Future<void> _load() async {
    if (!mounted) return;
    if (widget.isPersonal) {
      setState(_readProvidedSessions);
      if (!widget.includeReDemos) return;
      final version = ++_requestVersion;
      try {
        final response = await ref
            .read(authenticatedHttpClientProvider)
            .get(
              Uri.parse('${ApiConfig.baseUrl}/defense/re-demos/').replace(
                queryParameters: {
                  'start': _iso(_periodStart),
                  'end': _iso(_periodEnd),
                  'limit': '200',
                },
              ),
            )
            .timeout(const Duration(seconds: 30));
        if (!mounted || version != _requestVersion) return;
        if (response.statusCode != 200) {
          throw StateError('Unable to load re-demo appointments.');
        }
        final payload = jsonDecode(response.body) as Map;
        final teamIds = (widget.providedSessions ?? [])
            .map((row) => row['team_id'])
            .toSet();
        final rows = (payload['appointments'] as List? ?? [])
            .whereType<Map>()
            .where((row) => teamIds.contains(row['team_id']));
        setState(() {
          _demoError = null;
          _demoSessions = [
            for (final row in rows)
              if (row['status'] != 'cancelled')
                {
                  'activity_type': 're_demo',
                  're_demo_id': row['id'],
                  'session_id': row['activity_id'],
                  'source_schedule_id': row['source_schedule_id'],
                  'team_id': row['team_id'],
                  'team_name': row['team_name'],
                  'date': row['scheduled_date'],
                  'scope': 'capstone',
                  'event_name': 'Re-demo · ${row['stage_label']}',
                  'team_count': 1,
                  'year_levels': <String>[],
                  'room': row['room'],
                  'can_open': true,
                  'status_counts': {
                    row['status'] == 'done' ? 'completed' : 'scheduled': 1,
                  },
                  'time_blocks': [
                    {
                      'start': '${row['scheduled_date']}T${row['start_time']}',
                      'end':
                          DateTime.parse(
                                '${row['scheduled_date']}T${row['start_time']}',
                              )
                              .add(
                                Duration(
                                  minutes: (row['slot_duration'] as num)
                                      .toInt(),
                                ),
                              )
                              .toIso8601String(),
                    },
                  ],
                },
          ];
          _readProvidedSessions();
        });
      } catch (_) {
        if (mounted && version == _requestVersion) {
          setState(
            () => _demoError = 'Re-demo appointments could not be loaded.',
          );
        }
      }
      return;
    }
    final version = ++_requestVersion;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final uri = Uri.parse('${ApiConfig.dashboardsUrl}/schedule-planner/')
          .replace(
            queryParameters: {
              'start': _iso(_periodStart),
              'end': _iso(_periodEnd),
            },
          );
      final response = await ref.read(authenticatedHttpClientProvider).get(uri);
      if (!mounted || version != _requestVersion) return;
      if (response.statusCode != 200) {
        throw Exception('The calendar could not be loaded.');
      }
      final payload = jsonDecode(response.body) as Map<String, dynamic>;
      final sessions = (payload['sessions'] as List? ?? [])
          .whereType<Map>()
          .map(
            (item) => item.map((key, value) => MapEntry(key.toString(), value)),
          )
          .toList();
      setState(() {
        _sessions = sessions;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || version != _requestVersion) return;
      setState(() {
        _loading = false;
        _error = 'The calendar could not be loaded.';
      });
    }
  }

  void _changePeriod(int direction) {
    setState(() {
      _focusDay = _monthView
          ? DateTime(_focusDay.year, _focusDay.month + direction, 1)
          : _focusDay.add(Duration(days: direction * 7));
    });
    _load();
  }

  void _setMode(bool month) {
    if (_monthView == month) return;
    setState(() => _monthView = month);
    _load();
  }

  void _selectDay(DateTime day) {
    final previousStart = _iso(_periodStart);
    final previousEnd = _iso(_periodEnd);
    setState(() => _focusDay = DateTime(day.year, day.month, day.day));
    if (previousStart != _iso(_periodStart) ||
        previousEnd != _iso(_periodEnd)) {
      _load();
    }
  }

  void _openSession(Map<String, dynamic> session) {
    if (!_canOpenSession(session)) return;
    if (session['activity_type'] == 're_demo') {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(title: const Text('Re-demo')),
            body: ReDemoSession(
              appointmentId: (session['re_demo_id'] as num).toInt(),
            ),
          ),
        ),
      );
      return;
    }
    if (widget.isPersonal) {
      widget.onOpenTeam!(
        session['team_id'] as int,
        session['event_name'].toString(),
      );
      return;
    }
    context.go(
      Uri(
        path: '/${widget.workspace}/defense-board',
        queryParameters: {
          'date': session['date'].toString(),
          'session': session['session_id'].toString(),
          'scope': session['scope'].toString(),
        },
      ).toString(),
    );
  }

  List<Map<String, dynamic>> _onDay(DateTime day) =>
      _sessions.where((session) => session['date'] == _iso(day)).toList();

  bool _canOpenSession(Map<String, dynamic> session) =>
      session['activity_type'] == 're_demo'
      ? session['can_open'] == true
      : widget.isPersonal
      ? widget.onOpenTeam != null &&
            session['team_id'] is int &&
            session['can_open'] == true
      : widget.workspace == 'admin' || session['can_open'] == true;

  String _dayLabel(DateTime day) =>
      '${['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][day.weekday - 1]}, ${_months[day.month - 1]} ${day.day}, ${day.year}';

  bool _isPastDay(DateTime day) {
    final now = DateTime.now();
    return day.isBefore(DateTime(now.year, now.month, now.day));
  }

  Map<String, int> _statusCounts(Map<String, dynamic> session) {
    final raw = session['status_counts'] as Map?;
    return raw == null
        ? {'scheduled': (session['team_count'] as num?)?.toInt() ?? 0}
        : raw.map(
            (key, value) => MapEntry(key.toString(), (value as num).toInt()),
          );
  }

  bool _wasScheduled(Map<String, dynamic> session) =>
      _isPastDay(DateTime.parse(session['date'].toString())) ||
      (_statusCounts(session)['scheduled'] ?? 0) == 0;

  String _cohortLabel(Map<String, dynamic> session) {
    final years = (session['year_levels'] as List? ?? []).join(' / ');
    final program = session['scope'] == 'pit' ? 'PIT' : 'Capstone';
    return years.isEmpty ? program : '$years $program';
  }

  String _statusLabel(Map<String, dynamic> session) {
    final display = session['display_status']?.toString();
    if (widget.isPersonal && display != null && display.isNotEmpty) {
      if (display == 'scheduled') {
        return _wasScheduled(session) ? 'Past schedule' : 'Booked';
      }
      return defenseProgressLabel(display);
    }
    final counts = _statusCounts(session);
    final populated = counts.entries.where((entry) => entry.value > 0).toList();
    if (populated.length == 1) {
      return switch (populated.single.key) {
        'completed' => 'Completed',
        'archived' => 'Archived',
        'assessed' => 'Attempt assessed',
        _ => _wasScheduled(session) ? 'Past schedule' : 'Booked',
      };
    }
    return populated
        .map((entry) {
          final label = switch (entry.key) {
            'completed' => 'completed',
            'archived' => 'archived',
            'assessed' => 'assessed',
            _ => _wasScheduled(session) ? 'awaiting evaluation' : 'scheduled',
          };
          return '${entry.value} $label';
        })
        .join(' · ');
  }

  String _timeLabel(String raw) {
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    final hour = parsed.hour % 12 == 0 ? 12 : parsed.hour % 12;
    final minutes = ':${parsed.minute.toString().padLeft(2, '0')}';
    final suffix = parsed.hour < 12 ? 'AM' : 'PM';
    return '$hour$minutes $suffix';
  }

  String _timeBlocks(Map<String, dynamic> session) {
    final blocks = (session['time_blocks'] as List? ?? [])
        .whereType<Map>()
        .toList();
    if (blocks.isEmpty) return 'at a time to be confirmed';
    return blocks
        .map((block) {
          final start = block['start']?.toString() ?? '';
          final end = block['end']?.toString() ?? '';
          final nextDay =
              start.isNotEmpty &&
              end.isNotEmpty &&
              start.substring(0, 10) != end.substring(0, 10);
          return '${_timeLabel(start)} to ${_timeLabel(end)}${nextDay ? ' the next day' : ''}';
        })
        .join(', then ');
  }

  String _venueSummary(Map<String, dynamic> session) {
    final venues = (session['venues'] as List? ?? []).whereType<Map>().toList();
    if (venues.isEmpty) {
      return 'in ${session['room']} from ${_timeBlocks(session)}';
    }
    return venues
        .map(
          (venue) =>
              'in ${venue['room']} from ${_timeBlocks(venue.cast<String, dynamic>())}',
        )
        .join('; ');
  }

  Widget _navButton(IconData icon, String label, int direction) => Semantics(
    label: label,
    child: ShadIconButton.ghost(
      width: 32,
      height: 32,
      padding: EdgeInsets.zero,
      onPressed: () => _changePeriod(direction),
      icon: Icon(icon, size: 17),
    ),
  );

  /// Matches the Overview scope filter: a quiet track with a maroon selection.
  Widget _rangeSwitch() {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    Widget option(String label, bool month) {
      final selected = _monthView == month;
      return Semantics(
        selected: selected,
        child: ShadButton.ghost(
          size: ShadButtonSize.sm,
          height: 28 * scale,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          backgroundColor: selected
              ? DefensysTokens.maroonOf(context)
              : Colors.transparent,
          hoverBackgroundColor: selected
              ? DefensysTokens.maroonOf(context)
              : DefensysTokens.surfaceHigherOf(context),
          foregroundColor: selected
              ? Colors.white
              : DefensysTokens.textSecondaryOf(context),
          hoverForegroundColor: selected
              ? Colors.white
              : DefensysTokens.textPrimaryOf(context),
          onPressed: () => _setMode(month),
          child: Text(label),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: DefensysTokens.backgroundOf(context),
        borderRadius: BorderRadius.circular(DefensysTokens.radiusMd),
        border: Border.all(color: DefensysTokens.borderOf(context)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [option('Week', false), option('Month', true)],
      ),
    );
  }

  /// Borderless day: only the selected day, today and session days are marked.
  Widget _dayCell(DateTime day, {required bool outsideMonth}) {
    final sessions = _onDay(day);
    final scopes = sessions.map((session) => session['scope']).toSet();
    final isToday = _iso(day) == _iso(DateTime.now());
    final isFocusDay = _iso(day) == _iso(_focusDay);
    final dark = DefensysTokens.isDark(context);
    final secondary = DefensysTokens.textSecondaryOf(context);
    final eventColor = scopes.length == 1
        ? (scopes.contains('pit') ? _pit : _capstone)
        : secondary;
    final number = Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isFocusDay ? DefensysTokens.maroonOf(context) : null,
        border: isToday && !isFocusDay
            ? Border.all(color: secondary, width: 1.5)
            : null,
      ),
      child: Text(
        '${day.day}',
        style: TextStyle(
          color: isFocusDay
              ? Colors.white
              : outsideMonth
              ? secondary.withValues(alpha: 0.55)
              : DefensysTokens.textPrimaryOf(context),
          fontSize: 13,
          fontWeight: isToday || isFocusDay ? FontWeight.w700 : FontWeight.w500,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    return Expanded(
      child: Semantics(
        button: true,
        selected: isFocusDay,
        label:
            '${_dayLabel(day)}, ${sessions.length} ${widget.isPersonal ? 'defenses' : 'sessions'}. Show summaries',
        child: Padding(
          padding: const EdgeInsets.all(1),
          child: Material(
            color: sessions.isEmpty
                ? Colors.transparent
                : eventColor.withValues(alpha: dark ? 0.18 : 0.09),
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              key: ValueKey('planner-day-${_iso(day)}'),
              onTap: () => _selectDay(day),
              borderRadius: BorderRadius.circular(10),
              hoverColor: DefensysTokens.surfaceHigherOf(context),
              child: SizedBox(
                height: 48,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    number,
                    const SizedBox(height: 2),
                    SizedBox(
                      height: 6,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (scopes.contains('pit')) _dot(_pit),
                          if (scopes.contains('capstone')) _dot(_capstone),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _dot(Color color) => Container(
    width: 6,
    height: 6,
    margin: const EdgeInsets.symmetric(horizontal: 1.5),
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );

  @override
  Widget build(BuildContext context) {
    final dark = DefensysTokens.isDark(context);
    final muted = DefensysTokens.textSecondaryOf(context);
    final ink = DefensysTokens.textPrimaryOf(context);
    final days = List.generate(
      _periodEnd.difference(_periodStart).inDays + 1,
      (index) => _periodStart.add(Duration(days: index)),
    );
    final daySessions = _onDay(_focusDay);
    final isPastDay = _isPastDay(_focusDay);
    final teams = widget.isPersonal
        ? daySessions.map((session) => session['team_id']).toSet().length
        : daySessions.fold<int>(
            0,
            (sum, session) =>
                sum + ((session['team_count'] as num?)?.toInt() ?? 0),
          );
    final noun = daySessions.any((row) => row['activity_type'] == 're_demo')
        ? 'activity'
        : widget.isPersonal
        ? 'defense'
        : 'session';
    final nounPlural = noun == 'activity' ? 'activities' : '${noun}s';

    return Padding(
      padding: widget.padding,
      child: DefensysShadcnScope(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _navButton(
                      Icons.chevron_left,
                      _monthView ? 'Previous month' : 'Previous week',
                      -1,
                    ),
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 104),
                        child: Text(
                          _monthView
                              ? '${_months[_focusDay.month - 1]} ${_focusDay.year}'
                              : '${_months[_periodStart.month - 1].substring(0, 3)} ${_periodStart.day}–${_months[_periodEnd.month - 1].substring(0, 3)} ${_periodEnd.day}',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: ink,
                          ),
                        ),
                      ),
                    ),
                    _navButton(
                      Icons.chevron_right,
                      _monthView ? 'Next month' : 'Next week',
                      1,
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ShadButton.ghost(
                      size: ShadButtonSize.sm,
                      onPressed: () {
                        setState(() {
                          final now = DateTime.now();
                          _focusDay = DateTime(now.year, now.month, now.day);
                        });
                        _load();
                      },
                      child: const Text('Today'),
                    ),
                    const SizedBox(width: 8),
                    _rangeSwitch(),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (widget.description.isNotEmpty) ...[
              Text(
                widget.description,
                style: TextStyle(color: muted, fontSize: 11, height: 1.4),
              ),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                for (final weekday in _weekdays)
                  Expanded(
                    child: Center(
                      child: Text(
                        weekday,
                        style: TextStyle(
                          color: muted,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            for (var index = 0; index < days.length; index += 7)
              Row(
                children: [
                  for (final day in days.skip(index).take(7))
                    _dayCell(
                      day,
                      outsideMonth: _monthView && day.month != _focusDay.month,
                    ),
                ],
              ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _dot(_pit),
                  const SizedBox(width: 3),
                  Text('PIT', style: TextStyle(color: muted, fontSize: 11)),
                  const SizedBox(width: 10),
                  _dot(_capstone),
                  const SizedBox(width: 3),
                  Text(
                    'Capstone',
                    style: TextStyle(color: muted, fontSize: 11),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Divider(color: DefensysTokens.borderOf(context), height: 1),
            const SizedBox(height: 12),
            if (isPastDay) ...[
              Row(
                children: [
                  Icon(Icons.history_rounded, size: 14, color: muted),
                  const SizedBox(width: 5),
                  Text(
                    'Schedule history',
                    style: TextStyle(
                      color: muted,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
            ],
            Text(
              _loading
                  ? 'Loading sessions for ${_dayLabel(_focusDay)}…'
                  : _error != null
                  ? 'Schedule for ${_dayLabel(_focusDay)} is unavailable.'
                  : daySessions.isEmpty
                  ? '${_dayLabel(_focusDay)}: No $nounPlural ${isPastDay ? 'were ' : ''}scheduled.'
                  : '${_dayLabel(_focusDay)}: ${daySessions.length} ${daySessions.length == 1 ? '$noun ${isPastDay ? 'was' : 'is'}' : '$nounPlural ${isPastDay ? 'were' : 'are'}'} scheduled for $teams ${teams == 1 ? 'team' : 'teams'}.',
              style: TextStyle(
                color: ink,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (_demoError != null ||
                _loading ||
                _error != null ||
                daySessions.isNotEmpty)
              const SizedBox(height: 10),
            if (_demoError != null)
              Text(
                _demoError!,
                style: TextStyle(
                  fontFamily: DefensysTokens.fontFamilyInter,
                  color: muted,
                  fontSize: 12,
                ),
              ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 22),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              Row(
                children: [
                  Expanded(
                    child: Text(_error!, style: TextStyle(color: muted)),
                  ),
                  ShadButton.outline(
                    size: ShadButtonSize.sm,
                    onPressed: widget.onRetry ?? _load,
                    child: const Text('Retry'),
                  ),
                ],
              )
            else if (daySessions.isEmpty)
              const SizedBox.shrink()
            else
              for (final session in daySessions)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Material(
                    color: dark
                        ? DefensysTokens.mistInputFill
                        : const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(9),
                    child: InkWell(
                      key: ValueKey('planner-session-${session['session_id']}'),
                      onTap: _canOpenSession(session)
                          ? () => _openSession(session)
                          : null,
                      borderRadius: BorderRadius.circular(9),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          border: Border(
                            left: BorderSide(
                              color: session['scope'] == 'pit'
                                  ? _pit
                                  : _capstone,
                              width: 3,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${_cohortLabel(session)} · ${_statusLabel(session)}',
                                    style: TextStyle(
                                      color: muted,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      height: 1.4,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    widget.isPersonal
                                        ? '${session['team_name']} ${_wasScheduled(session) ? 'was' : 'is'} scheduled for ${session['event_name']} ${_venueSummary(session)}.'
                                        : '${session['event_name']} ${_wasScheduled(session) ? 'had' : 'has'} ${session['team_count']} ${session['team_count'] == 1 ? 'team' : 'teams'} scheduled ${_venueSummary(session)}.',
                                    style: TextStyle(
                                      color: ink,
                                      fontSize: 12.5,
                                      height: 1.4,
                                    ),
                                  ),
                                  if (session['materials_readiness']
                                      is Map) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      '${(session['materials_readiness'] as Map)['submitted_total']}/${(session['materials_readiness'] as Map)['required_total']} defense materials uploaded',
                                      style: TextStyle(
                                        fontFamily:
                                            DefensysTokens.fontFamilyInter,
                                        color: muted,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                  if (!_canOpenSession(session)) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      'Other cohort · For planning',
                                      style: TextStyle(
                                        color: muted,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (_canOpenSession(session)) ...[
                              const SizedBox(width: 8),
                              Icon(
                                Icons.arrow_forward_rounded,
                                size: 16,
                                color: muted,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
