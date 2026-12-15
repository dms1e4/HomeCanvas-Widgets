// Pomodoro: a kitchen timer for the panel.
//
// Not just thirty minutes of work: focus, a short break and a long break,
// each as long as the settings say. The time stays right even if the tile
// disappears behind a video or the screen goes off, because the end of
// each phase is a fixed time of day, and missed ticks are caught up on the
// way back.
//
// No network, no files: just the timer inside the widget.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/fit_canvas.dart';
import 'package:home_canvas/dashboard/widgets/tile_bits.dart';
import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/services/config_service.dart';
import 'package:home_canvas/services/dashboard_service.dart';
import 'package:home_canvas/services/timer_sounds.dart';
import 'package:home_canvas/widgets/pause_when_hidden.dart';
import 'package:home_canvas/widgets/shown_timers.dart';

/// The Pomodoro's three phases.
enum PomodoroPhase { focus, shortBreak, longBreak }

/// The lengths chosen in the widget's settings.
class PomodoroSettings {
  const PomodoroSettings({
    required this.focus,
    required this.shortBreak,
    required this.longBreak,
    required this.rounds,
    required this.autoStart,
  });

  final Duration focus;
  final Duration shortBreak;
  final Duration longBreak;
  final int rounds;
  final bool autoStart;

  @override
  bool operator ==(Object other) =>
      other is PomodoroSettings &&
      other.focus == focus &&
      other.shortBreak == shortBreak &&
      other.longBreak == longBreak &&
      other.rounds == rounds &&
      other.autoStart == autoStart;

  @override
  int get hashCode =>
      Object.hash(focus, shortBreak, longBreak, rounds, autoStart);
}

/// The timer's logic, with no widget and no clock of its own: every method
/// is given the time to use, so tests can move time on as they like.
class PomodoroClock {
  PomodoroClock(PomodoroSettings settings) : _settings = settings {
    _remaining = total;
  }

  PomodoroSettings _settings;
  PomodoroPhase _phase = PomodoroPhase.focus;

  /// Focus sessions finished in the current round: 0…[rounds].
  int _completed = 0;

  Duration _remaining = Duration.zero;
  DateTime? _deadline;
  bool _running = false;
  int _finished = 0;

  PomodoroSettings get settings => _settings;
  PomodoroPhase get phase => _phase;
  int get completed => _completed;
  int get rounds => _settings.rounds;
  bool get running => _running;

  /// How many phases have run out of time on their own. A skipped phase
  /// doesn't count; compare before and after a tick to know whether a phase
  /// just ended.
  int get finished => _finished;

  /// Time left in the phase; never below zero.
  Duration get remaining => _remaining;

  /// How long the whole phase lasts with the current settings.
  Duration get total => switch (_phase) {
    PomodoroPhase.focus => _settings.focus,
    PomodoroPhase.shortBreak => _settings.shortBreak,
    PomodoroPhase.longBreak => _settings.longBreak,
  };

  /// From 1 (just started) to 0 (finished): how much of the phase is left.
  double get progress {
    final whole = total.inMilliseconds;
    if (whole <= 0) return 0;
    return (_remaining.inMilliseconds / whole).clamp(0.0, 1.0);
  }

  /// Zero-based index of the focus session under way, or just finished.
  int get sessionIndex => _completed.clamp(0, math.max(0, rounds - 1));

  /// Starts (or resumes) the current phase.
  void start(DateTime now) {
    if (_running) return;
    if (_remaining <= Duration.zero) _remaining = total;
    _running = true;
    _deadline = now.add(_remaining);
  }

  /// Stops the timer, keeping the time left.
  void pause(DateTime now) {
    if (!_running) return;
    tick(now);
    if (!_running) return;
    final left = _deadline!.difference(now);
    _remaining = left.isNegative ? Duration.zero : left;
    _running = false;
    _deadline = null;
  }

  void toggle(DateTime now) => _running ? pause(now) : start(now);

  /// Puts the current phase back to its start, paused. The round stays as it
  /// is.
  void reset() {
    _running = false;
    _deadline = null;
    _remaining = total;
  }

  /// Moves on to the next phase. A skipped focus session doesn't count as
  /// finished; if the timer was running, the next phase starts straight away.
  void skip(DateTime now) {
    final runNext = _running;
    _advance(at: now, countFocus: false, runNext: runNext);
  }

  /// Runs the timer on to [now], finishing more than one phase if several
  /// ran out in the meantime (the screen off, a full-screen video).
  void tick(DateTime now) {
    if (!_running || _deadline == null) return;
    var guard = 0;
    while (!now.isBefore(_deadline!) && guard++ < 10000) {
      final finishedAt = _deadline!;
      _advance(at: finishedAt, countFocus: true, runNext: _settings.autoStart);
      _finished++;
      if (!_running) break;
    }
    if (_running) {
      final left = _deadline!.difference(now);
      _remaining = left.isNegative ? Duration.zero : left;
    }
  }

  /// Takes new lengths: the current phase starts again from the beginning,
  /// paused.
  void updateSettings(PomodoroSettings settings) {
    _settings = settings;
    _completed = _completed.clamp(0, math.max(1, settings.rounds));
    _running = false;
    _deadline = null;
    _remaining = total;
  }

  void _advance({
    required DateTime at,
    required bool countFocus,
    required bool runNext,
  }) {
    switch (_phase) {
      case PomodoroPhase.focus:
        if (countFocus) {
          _completed = math.min(_completed + 1, math.max(1, rounds));
        }
        _phase = _completed >= rounds
            ? PomodoroPhase.longBreak
            : PomodoroPhase.shortBreak;
      case PomodoroPhase.shortBreak:
        _phase = PomodoroPhase.focus;
      case PomodoroPhase.longBreak:
        _phase = PomodoroPhase.focus;
        _completed = 0;
    }
    _remaining = total;
    if (runNext) {
      _running = true;
      _deadline = at.add(_remaining);
    } else {
      _running = false;
      _deadline = null;
    }
  }
}

/// "25:00", "04:59": seconds round up, so the display shows "25:00" just
/// after starting and "00:01" in the last second.
String formatPomodoroClock(Duration left) {
  final millis = left.inMilliseconds;
  final seconds = millis <= 0 ? 0 : (millis / 1000).ceil();
  final m = seconds ~/ 60;
  final s = seconds % 60;
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

/// The Pomodoro timer on screen: the ring of time, the phase, the round's
/// dots and the three controls (reset, start or pause, skip).
class PomodoroWidget extends StatefulWidget {
  const PomodoroWidget({
    super.key,
    required this.w,
    this.now,
    this.playSound,
    this.stopSound,
  });

  final DashboardWidgetContext w;

  /// The clock to use: a fake one in tests, the system's on the panel.
  final DateTime Function()? now;

  /// Plays the sound of a finished phase; the panel's TimerSounds by default,
  /// a fake in tests.
  final Future<void> Function(String sound)? playSound;

  /// Stops a sound that is playing; the panel's TimerSounds by default, a
  /// fake in tests.
  final Future<void> Function()? stopSound;

  @override
  State<PomodoroWidget> createState() => _PomodoroWidgetState();
}

/// Timers kept in memory by widget id: the panel takes down the tiles of
/// pages that aren't on screen (and turns the pages by itself), but a
/// Pomodoro must keep running and be where it was when its page comes back.
class _PomodoroMemory {
  static final Map<String, PomodoroClock> clocks = {};
}

class _PomodoroWidgetState extends State<PomodoroWidget>
    with PauseWhenHidden, ShownTimers {
  late PomodoroClock _clock;
  Timer? _ticker;
  bool _ringing = false;
  int _playRun = 0;

  DateTime _now() => (widget.now ?? DateTime.now)();

  String _soundOption() => widget.w.option<String>('sound', 'chime');

  @override
  void initState() {
    super.initState();
    final settings = _readSettings(widget.w);
    final id = widget.w.config.id;
    final remembered = _PomodoroMemory.clocks[id];
    if (remembered != null) {
      if (remembered.settings != settings) {
        remembered.updateSettings(settings);
      }
      _clock = remembered;
      // Catch up on the time that passed while the tile was gone.
      if (_tickClock()) _playEndSound();
    } else {
      _clock = PomodoroClock(settings);
      _PomodoroMemory.clocks[id] = _clock;
    }
    if (_clock.running) _startTicker();
  }

  @override
  void didUpdateWidget(covariant PomodoroWidget old) {
    super.didUpdateWidget(old);
    final id = widget.w.config.id;
    final settings = _readSettings(widget.w);
    if (id != old.w.config.id) {
      // The tile was handed another widget's configuration: pick up that
      // widget's clock, catch up on the time it ran on its own, and tick it
      // again if it is still running.
      _stopTicker();
      _clock = _PomodoroMemory.clocks.putIfAbsent(
        id,
        () => PomodoroClock(settings),
      );
      if (_clock.settings != settings) _clock.updateSettings(settings);
      if (_tickClock()) _playEndSound();
      if (_clock.running) _startTicker();
      return;
    }
    if (settings != _clock.settings) {
      _stopTicker();
      _clock.updateSettings(settings);
    }
  }

  @override
  void dispose() {
    // The clock stays in [_PomodoroMemory]; only the ticker goes.
    _stopTicker();
    super.dispose();
  }

  /// Moves the clock on to now; true when a phase ran out on its own.
  bool _tickClock() {
    final before = _clock.finished;
    _clock.tick(_now());
    return _clock.finished > before;
  }

  void _playEndSound() {
    final sound = _soundOption();
    if (sound == TimerSounds.none) return;
    unawaited(_ringOnce(sound));
  }

  Future<void> _ringOnce(String sound) async {
    final run = ++_playRun;
    _ringing = true;
    try {
      await _playSound(sound);
    } catch (_) {
      // A sound that cannot play must never get in the timer's way.
    } finally {
      if (run == _playRun) _ringing = false;
    }
  }

  Future<void> _playSound(String sound) async {
    final play = widget.playSound;
    if (play != null) {
      await play(sound);
      return;
    }
    if (!mounted) return;
    try {
      final inbox = context.read<ConfigService>().config.shareInbox;
      if (inbox.dndMuted) return;
      final sounds = context.read<DashboardService>().timerSounds;
      if (sounds == null) return;
      await sounds.play(sound, volume: inbox.timerOut);
    } on ProviderNotFoundException {
      // No services around (the editor's preview, a bare test): no sound.
    }
  }

  /// Stops the phase-end sound on any touch, without touching the timer.
  void _silence() {
    if (!_ringing) return;
    _ringing = false;
    _playRun++;
    final stop = widget.stopSound;
    if (stop != null) {
      try {
        _ignore(stop());
      } catch (_) {}
      return;
    }
    if (!mounted) return;
    try {
      final sounds = context.read<DashboardService>().timerSounds;
      if (sounds != null) _ignore(sounds.stop());
    } on ProviderNotFoundException {
      // Nothing to stop.
    }
  }

  void _ignore(Future<void> future) {
    unawaited(future.then((_) {}, onError: (_) {}));
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = everyWhileShown(const Duration(seconds: 1), _onTick);
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  void _onTick() {
    if (!mounted) return;
    final wasRunning = _clock.running;
    final ended = _tickClock();
    if (ended) _playEndSound();
    if (wasRunning && !_clock.running) _stopTicker();
    setState(() {});
  }

  void _toggle() {
    _silence();
    var ended = false;
    setState(() {
      if (_clock.running) {
        final before = _clock.finished;
        _clock.pause(_now());
        ended = _clock.finished > before;
        _stopTicker();
      } else {
        _clock.start(_now());
        _startTicker();
      }
    });
    if (ended) _playEndSound();
  }

  void _reset() {
    _silence();
    setState(() {
      _clock.reset();
      _stopTicker();
    });
  }

  void _skip() {
    _silence();
    setState(() {
      _clock.skip(_now());
      if (_clock.running) {
        _startTicker();
      } else {
        _stopTicker();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.w.theme;
    final clock = _clock;
    final focus = clock.phase == PomodoroPhase.focus;
    final colour = focus ? t.accent : StatusColours.of(t).good;
    final label = tileCased(t, switch (clock.phase) {
      PomodoroPhase.focus => tr('widget.pomodoro.focus', 'Focus'),
      PomodoroPhase.shortBreak => tr(
        'widget.pomodoro.shortBreak',
        'Short break',
      ),
      PomodoroPhase.longBreak => tr('widget.pomodoro.longBreak', 'Long break'),
    });
    final status = clock.running
        ? tr('widget.pomodoro.running', 'Running')
        : (clock.remaining == clock.total
              ? tr('widget.pomodoro.ready', 'Ready')
              : tr('widget.pomodoro.paused', 'Paused'));

    final ring = _PomodoroRing(
      progress: clock.progress,
      colour: colour,
      textSecondary: t.textSecondary,
      time: formatPomodoroClock(clock.remaining),
      status: status,
    );

    final phaseLabel = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: colour,
        fontSize: 15,
        fontWeight: FontWeight.w700,
        height: 1.05,
        letterSpacing: t.isLcars ? 0.7 : null,
      ),
    );

    final dots = KeyedSubtree(
      key: const ValueKey('pomodoro-dots'),
      child: _RoundDots(
        completed: clock.completed,
        rounds: clock.rounds,
        colour: colour,
        idle: t.textSecondary,
      ),
    );

    final controls = _Controls(
      running: clock.running,
      colour: colour,
      onToggle: _toggle,
      onReset: _reset,
      onSkip: _skip,
      theme: t,
    );

    // On a tile taller than it is wide (2×3) the dots take a line of their
    // own under the phase; on the square tiles they sit beside it.
    Widget narrowFace({required bool tall}) {
      final wheel = Expanded(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: AspectRatio(aspectRatio: 1, child: ring),
          ),
        ),
      );
      if (tall) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: phaseLabel,
            ),
            const SizedBox(height: 4),
            Align(alignment: Alignment.centerLeft, child: dots),
            wheel,
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: phaseLabel,
                ),
              ),
              const SizedBox(width: 4),
              dots,
            ],
          ),
          wheel,
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, c) {
        if (!c.hasBoundedWidth ||
            !c.hasBoundedHeight ||
            c.maxWidth <= 0 ||
            c.maxHeight <= 0) {
          return const SizedBox.shrink();
        }
        final size = c.biggest;
        final wide = size.width >= size.height * 1.2;
        Widget body;
        if (wide) {
          final side = math.min(size.height * 0.94, size.width * 0.5);
          body = Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: side,
                child: Center(
                  child: SizedBox.square(dimension: side, child: ring),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: FitCanvas(
                        designHeight: 100,
                        maxScale: 3,
                        builder: (context, design) => Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: phaseLabel,
                            ),
                            const SizedBox(height: 3),
                            dots,
                          ],
                        ),
                      ),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 280),
                      child: controls,
                    ),
                  ],
                ),
              ),
            ],
          );
        } else {
          final tall = size.height > size.width * 1.1;
          body = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: FitCanvas(
                  designHeight: 100,
                  maxScale: 3,
                  builder: (context, design) => narrowFace(tall: tall),
                ),
              ),
              const SizedBox(height: 2),
              controls,
            ],
          );
        }
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => _silence(),
          child: body,
        );
      },
    );
  }
}

PomodoroSettings _readSettings(DashboardWidgetContext w) {
  int minutes(String key, int fallback, int lo, int hi) {
    final v = w.option<Object>(key, fallback);
    final n = v is num ? v.round() : int.tryParse('$v') ?? fallback;
    return n.clamp(lo, hi);
  }

  final rounds = minutes('rounds', 4, 1, 10);
  final v = w.option<Object>('autoStart', true);
  final auto = v is bool ? v : '$v'.toLowerCase() != 'false';
  return PomodoroSettings(
    focus: Duration(minutes: minutes('focusMinutes', 25, 1, 180)),
    shortBreak: Duration(minutes: minutes('shortBreakMinutes', 5, 1, 90)),
    longBreak: Duration(minutes: minutes('longBreakMinutes', 15, 1, 180)),
    rounds: rounds,
    autoStart: auto,
  );
}

/// The ring of time running down, with the minutes and the state in the
/// middle.
class _PomodoroRing extends StatelessWidget {
  const _PomodoroRing({
    required this.progress,
    required this.colour,
    required this.textSecondary,
    required this.time,
    required this.status,
  });

  final double progress;
  final Color colour;
  final Color textSecondary;
  final String time;
  final String status;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final side = math.min(c.maxWidth, c.maxHeight);
        return CustomPaint(
          painter: _RingPainter(
            progress: progress,
            colour: colour,
            track: textSecondary.withValues(alpha: 0.18),
          ),
          child: Padding(
            padding: EdgeInsets.all(side * 0.16),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      time,
                      maxLines: 1,
                      style: TextStyle(
                        color: colour,
                        fontSize: side * 0.255,
                        fontWeight: FontWeight.w600,
                        height: 1.05,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    SizedBox(height: side * 0.015),
                    Text(
                      status,
                      maxLines: 1,
                      style: TextStyle(
                        color: textSecondary,
                        fontSize: side * 0.08,
                        fontWeight: FontWeight.w600,
                        height: 1.1,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.progress,
    required this.colour,
    required this.track,
  });

  final double progress;
  final Color colour;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    if (side <= 0) return;
    final centre = size.center(Offset.zero);
    final stroke = math.max(2.5, side * 0.05);
    final radius = (side - stroke) / 2 - side * 0.01;
    final rect = Rect.fromCircle(center: centre, radius: radius);
    canvas.drawCircle(
      centre,
      radius,
      Paint()..color = colour.withValues(alpha: 0.07),
    );
    canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke,
    );
    final sweep = 2 * math.pi * progress.clamp(0.0, 1.0);
    if (sweep <= 0) return;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..color = colour
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.colour != colour || old.track != track;
}

/// A dot for each session of the round: filled for those done, a ring for
/// the one under way, faint for those to come.
class _RoundDots extends StatelessWidget {
  const _RoundDots({
    required this.completed,
    required this.rounds,
    required this.colour,
    required this.idle,
  });

  final int completed;
  final int rounds;
  final Color colour;
  final Color idle;

  @override
  Widget build(BuildContext context) {
    const dot = 7.0;
    return Semantics(
      label: tr(
        'widget.pomodoro.sessionsDone',
        'Sessions done: {done} of {rounds}',
        {'done': completed, 'rounds': rounds},
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < rounds; i++) ...[
              if (i > 0) const SizedBox(width: 3),
              Container(
                width: dot,
                height: dot,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < completed ? colour : Colors.transparent,
                  border: Border.all(
                    color: i < completed
                        ? colour
                        : (i == completed
                              ? colour.withValues(alpha: 0.85)
                              : idle.withValues(alpha: 0.4)),
                    width: i == completed ? 1.4 : 1,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The timer's three controls in real pixels, outside the scaled canvas:
/// reset and skip are 48×48 touch targets, start or pause fills the room
/// between them.
class _Controls extends StatelessWidget {
  const _Controls({
    required this.running,
    required this.colour,
    required this.onToggle,
    required this.onReset,
    required this.onSkip,
    required this.theme,
  });

  final bool running;
  final Color colour;
  final VoidCallback onToggle;
  final VoidCallback onReset;
  final VoidCallback onSkip;
  final DashboardTheme theme;

  @override
  Widget build(BuildContext context) {
    final radius = tileCorner(theme, 999);
    final shape = radius >= 50 ? BorderRadius.circular(24) : BorderRadius.zero;
    return LayoutBuilder(
      builder: (context, c) {
        final gap = c.maxWidth < 170 ? 2.0 : 6.0;
        return SizedBox(
          height: 48,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SquareButton(
                key: const ValueKey('pomodoro-reset'),
                icon: Icons.replay_rounded,
                label: tr('widget.pomodoro.reset', 'Reset'),
                colour: theme.textSecondary,
                background: theme.textSecondary.withValues(alpha: 0.10),
                shape: shape,
                onTap: onReset,
              ),
              SizedBox(width: gap),
              Expanded(
                child: Semantics(
                  button: true,
                  label: running
                      ? tr('widget.pomodoro.pause', 'Pause')
                      : tr('widget.pomodoro.start', 'Start'),
                  child: GestureDetector(
                    key: const ValueKey('pomodoro-toggle'),
                    behavior: HitTestBehavior.opaque,
                    onTap: onToggle,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colour,
                        borderRadius: shape,
                      ),
                      child: Center(
                        child: Icon(
                          running
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 26,
                          color: inkOn(colour),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(width: gap),
              _SquareButton(
                key: const ValueKey('pomodoro-skip'),
                icon: Icons.skip_next_rounded,
                label: tr('widget.pomodoro.skip', 'Skip to the next phase'),
                colour: theme.textSecondary,
                background: theme.textSecondary.withValues(alpha: 0.10),
                shape: shape,
                onTap: onSkip,
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SquareButton extends StatelessWidget {
  const _SquareButton({
    super.key,
    required this.icon,
    required this.label,
    required this.colour,
    required this.background,
    required this.shape,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color colour;
  final Color background;
  final BorderRadius shape;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 48,
          height: 48,
          child: DecoratedBox(
            decoration: BoxDecoration(color: background, borderRadius: shape),
            child: Center(child: Icon(icon, size: 24, color: colour)),
          ),
        ),
      ),
    );
  }
}

final pomodoroWidgetType = DashboardWidgetType(
  type: 'pomodoro',
  category: WidgetCategory.timeAndDay,
  name: 'Pomodoro',
  description:
      'A Pomodoro timer: focus sessions with a short break after each and a '
      'long break after every round, with a sound when a phase ends. Tap to '
      'start, pause or skip.',
  glyph: '🍅',
  defaultWidth: 3,
  defaultHeight: 2,
  minWidth: 2,
  minHeight: 2,
  fitsItself: true,
  options: const [
    WidgetOption(
      key: 'focusMinutes',
      label: 'Focus (minutes)',
      kind: OptionKind.number,
      defaultValue: 25,
      help: 'How long a focus session lasts.',
    ),
    WidgetOption(
      key: 'shortBreakMinutes',
      label: 'Short break (minutes)',
      kind: OptionKind.number,
      defaultValue: 5,
      help: 'The break after each session.',
    ),
    WidgetOption(
      key: 'longBreakMinutes',
      label: 'Long break (minutes)',
      kind: OptionKind.number,
      defaultValue: 15,
      help: 'The break after the last session of a round.',
    ),
    WidgetOption(
      key: 'rounds',
      label: 'Sessions before a long break',
      kind: OptionKind.number,
      defaultValue: 4,
      help: 'How many focus sessions come before the long break.',
    ),
    WidgetOption(
      key: 'autoStart',
      label: 'Start the next phase automatically',
      kind: OptionKind.boolean,
      defaultValue: true,
      help:
          'When off, the timer stops at the end of each phase and waits '
          'for a tap.',
    ),
    WidgetOption(
      key: 'sound',
      label: 'Sound when a phase ends',
      kind: OptionKind.choice,
      defaultValue: 'chime',
      choices: TimerSounds.defaultChoices,
      choicesFrom: 'timerSounds',
      help:
          'Plays once when a phase runs out by itself. Any tap on the tile '
          'silences it.',
    ),
  ],
  preview: const [
    PreviewLine('Focus', scale: 0.12, accent: true, centre: true),
    PreviewLine('25:00', scale: 0.36, centre: true),
    PreviewLine('Ready · 1 of 4', scale: 0.09, muted: true, centre: true),
  ],
  build: (context, w) => PomodoroWidget(w: w),
);

/// What this add-on brings: the panel registers each of these.
final widgetTypes = <DashboardWidgetType>[pomodoroWidgetType];

/// For the editor's single-file Custom widget upload.
final widgetType = pomodoroWidgetType;
