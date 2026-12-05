import 'dart:async';

import 'package:flutter/material.dart';

import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/fit_canvas.dart';
import 'package:home_canvas/dashboard/widgets/tile_bits.dart';
import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/services/meeting_recorder.dart';
import 'package:home_canvas/time_format.dart';
import 'package:home_canvas/widgets/pause_when_hidden.dart';
import 'package:home_canvas/widgets/shown_timers.dart';

import 'meeting.dart';
import 'meetings_screen.dart';
import 'note_taker.dart' show noteTaker;
import 'note_taker_service.dart';

/// The recording red that says, across the room, that it is listening.
const recordingRed = Color(0xFFE5484D);

/// Start and stop taking notes, and the latest meeting's.
///
/// While it records, the tile says so plainly — a red dot and the time —
/// with the last few things heard, so nobody in the room is in any doubt.
class NoteTile extends StatefulWidget {
  const NoteTile({super.key, required this.w, this.taker});

  final DashboardWidgetContext w;

  /// For a test; otherwise what the add-on was started with.
  final NoteTaker? taker;

  @override
  State<NoteTile> createState() => _NoteTileState();
}

class _NoteTileState extends State<NoteTile>
    with PauseWhenHidden, ShownTimers {
  Timer? _clock;
  Timer? _notice;
  bool _blink = true;

  NoteTaker? get _taker => widget.taker ?? noteTaker;

  @override
  void initState() {
    super.initState();
    _clock = everyWhileShown(const Duration(seconds: 1), () {
      final recording = _taker?.recorder.state == RecorderState.recording;
      if (recording && mounted) setState(() => _blink = !_blink);
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _notice?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.w.theme;
    final taker = _taker;
    if (taker == null) {
      return TileMessage(
        tr(
          'noteTaker.notStarted',
          'The note taker starts once the panel restarts.',
        ),
        theme: t,
      );
    }
    return ListenableBuilder(
      listenable: taker,
      builder: (context, _) {
        final recorder = taker.recorder;
        // A notice is shown for a while, then let go.
        if (taker.notice != null && _notice == null) {
          _notice = Timer(const Duration(seconds: 40), () {
            _notice = null;
            taker.seen();
          });
        }
        return FitCanvas(
          designHeight: 150,
          maxScale: 3,
          builder: (context, size) => recorder.busy
              ? _recording(t, taker, size)
              : _idle(context, t, taker, size),
        );
      },
    );
  }

  Widget _recording(DashboardTheme t, NoteTaker taker, Size size) {
    final recorder = taker.recorder;
    final state = recorder.state;
    final heard = recorder.lines;
    final label = switch (state) {
      RecorderState.starting => tr('noteTaker.starting', 'Getting ready…'),
      RecorderState.finishing => tr(
        'noteTaker.finishing',
        'Telling the voices apart…',
      ),
      _ => tr('noteTaker.recording', 'Taking notes'),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            AnimatedOpacity(
              duration: const Duration(milliseconds: 400),
              opacity: state == RecorderState.recording && !_blink ? 0.25 : 1,
              child: Container(
                width: 14,
                height: 14,
                decoration: const BoxDecoration(
                  color: recordingRed,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                tileCased(t, label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: t.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Text(
              playTime(recorder.elapsed),
              style: TextStyle(
                color: t.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _Level(theme: t, level: recorder.level),
        const SizedBox(height: 8),
        Expanded(
          child: heard.isEmpty
              ? Text(
                  tr('noteTaker.listening', 'Listening…'),
                  style: TextStyle(color: t.textSecondary, fontSize: 12),
                )
              : _LastHeard(theme: t, lines: heard),
        ),
        const SizedBox(height: 6),
        _PillButton(
          theme: t,
          icon: Icons.stop_rounded,
          label: tr('noteTaker.stop', 'Stop'),
          colour: recordingRed,
          onTap: state == RecorderState.recording ? taker.stop : null,
        ),
      ],
    );
  }

  Widget _idle(
    BuildContext context,
    DashboardTheme t,
    NoteTaker taker,
    Size size,
  ) {
    final installed = MeetingRecorder.installed || widget.taker != null;
    final latest = taker.meetings.firstOrNull;
    final problem = taker.recorder.state == RecorderState.failed
        ? taker.recorder.problem
        : null;
    final line = problem ?? taker.notice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Row(
            children: [
              Semantics(
                button: true,
                label: tr('noteTaker.start', 'Take notes'),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: installed
                      ? () {
                          taker.recorder.dismiss();
                          unawaited(taker.start());
                        }
                      : null,
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: installed
                          ? recordingRed.withValues(alpha: 0.9)
                          : t.textSecondary.withValues(alpha: 0.2),
                    ),
                    child: const Icon(
                      Icons.mic_rounded,
                      color: Colors.white,
                      size: 34,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tileCased(t, tr('noteTaker.start', 'Take notes')),
                      style: TextStyle(
                        color: t.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      installed
                          ? line ??
                                tr(
                                  'noteTaker.hint',
                                  'Or say “hey canvas, take notes”',
                                )
                          : tr(
                              'noteTaker.notInstalled',
                              'Needs the panel’s speech engine: run '
                                  'install.sh --voice',
                            ),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: line != null ? recordingRed : t.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (latest != null) ...[
          const SizedBox(height: 8),
          _Latest(
            theme: t,
            meeting: latest,
            doing: taker.doing(latest),
            onTap: () =>
                Navigator.of(context).push(MeetingsScreen.route(taker, latest)),
          ),
        ],
      ],
    );
  }
}

/// How loud the room is, as a bar.
class _Level extends StatelessWidget {
  const _Level({required this.theme, required this.level});

  final DashboardTheme theme;
  final double level;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: SizedBox(
        height: 6,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: theme.textSecondary.withValues(alpha: 0.15)),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: level.clamp(0.0, 1.0),
              child: ColoredBox(color: theme.accent),
            ),
          ],
        ),
      ),
    );
  }
}

/// The last few things heard, the newest at the bottom, the older fading.
class _LastHeard extends StatelessWidget {
  const _LastHeard({required this.theme, required this.lines});

  final DashboardTheme theme;
  final List<HeardLine> lines;

  @override
  Widget build(BuildContext context) {
    final last = lines.length > 3 ? lines.sublist(lines.length - 3) : lines;
    return ClipRect(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < last.length; i++)
            Text(
              last[i].text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.textSecondary.withValues(
                  alpha: 0.45 + 0.55 * (i + 1) / last.length,
                ),
                fontSize: 12,
                height: 1.25,
              ),
            ),
        ],
      ),
    );
  }
}

/// The latest meeting, a line or two: what it was, and where its notes are.
class _Latest extends StatelessWidget {
  const _Latest({
    required this.theme,
    required this.meeting,
    required this.doing,
    required this.onTap,
  });

  final DashboardTheme theme;
  final Meeting meeting;
  final String? doing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = theme;
    final n = meeting.notes;
    final status =
        doing ??
        switch (meeting.stage) {
          MeetingStage.waiting => meeting.problem ?? '',
          MeetingStage.writing => tr('noteTaker.writing', 'Writing the notes…'),
          _ when n != null && n.actions.isNotEmpty => tr(
            'noteTaker.actionCount',
            '{n} to do',
            {'n': '${n.actions.length}'},
          ),
          _ => '',
        };
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: t.textSecondary.withValues(alpha: 0.08),
          ),
          child: Row(
            children: [
              Icon(Icons.notes_rounded, size: 16, color: t.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      meeting.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: t.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      [
                        '${hhmm(meeting.started)} · '
                            '${Meeting.minutes(meeting.length)}',
                        if (status.isNotEmpty) status,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: t.textSecondary, fontSize: 11),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 16, color: t.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  const _PillButton({
    required this.theme,
    required this.icon,
    required this.label,
    required this.colour,
    required this.onTap,
  });

  final DashboardTheme theme;
  final IconData icon;
  final String label;
  final Color colour;

  /// Null while it can't be pressed.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = onTap == null ? theme.textSecondary : colour;
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: c.withValues(alpha: 0.15),
            border: Border.all(color: c.withValues(alpha: 0.6)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: c),
              const SizedBox(width: 6),
              Text(
                tileCased(theme, label),
                style: TextStyle(
                  color: c,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
