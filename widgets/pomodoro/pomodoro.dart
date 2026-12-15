// Pomodoro: un timer da cucina per il pannello.
//
// Trenta minuti di lavoro? No: focus, pausa breve e pausa lunga, con le
// durate che si scelgono dalle impostazioni. Il tempo resta giusto anche se
// il tile sparisce dietro un video o lo schermo si spegne, perché la fine di
// ogni fase è un'ora assoluta e i tick che saltano si recuperano al ritorno.
//
// Nessuna rete, nessun file: solo il timer dentro il widget.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/fit_canvas.dart';
import 'package:home_canvas/dashboard/widgets/tile_bits.dart';
import 'package:home_canvas/widgets/pause_when_hidden.dart';
import 'package:home_canvas/widgets/shown_timers.dart';

/// Le tre fasi del Pomodoro.
enum PomodoroPhase { focus, shortBreak, longBreak }

/// Le durate che l'utente sceglie dalle impostazioni del widget.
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

/// La logica del timer, senza widget e senza orologio proprio: ogni metodo
/// riceve l'ora da usare, così i test possono far passare il tempo a piacere.
class PomodoroClock {
  PomodoroClock(PomodoroSettings settings) : _settings = settings {
    _remaining = total;
  }

  PomodoroSettings _settings;
  PomodoroPhase _phase = PomodoroPhase.focus;

  /// Sessioni di focus completate nel giro corrente: 0…[rounds].
  int _completed = 0;

  Duration _remaining = Duration.zero;
  DateTime? _deadline;
  bool _running = false;

  PomodoroSettings get settings => _settings;
  PomodoroPhase get phase => _phase;
  int get completed => _completed;
  int get rounds => _settings.rounds;
  bool get running => _running;

  /// Quanto manca alla fine della fase; mai sotto zero.
  Duration get remaining => _remaining;

  /// Quanto dura la fase intera con le impostazioni attuali.
  Duration get total => switch (_phase) {
    PomodoroPhase.focus => _settings.focus,
    PomodoroPhase.shortBreak => _settings.shortBreak,
    PomodoroPhase.longBreak => _settings.longBreak,
  };

  /// Da 1 (appena partita) a 0 (finita): quanta fase resta.
  double get progress {
    final whole = total.inMilliseconds;
    if (whole <= 0) return 0;
    return (_remaining.inMilliseconds / whole).clamp(0.0, 1.0);
  }

  /// Zero-based index of the focus session under way, or just finished.
  int get sessionIndex => _completed.clamp(0, math.max(0, rounds - 1));

  /// Avvia (o riprende) la fase corrente.
  void start(DateTime now) {
    if (_running) return;
    if (_remaining <= Duration.zero) _remaining = total;
    _running = true;
    _deadline = now.add(_remaining);
  }

  /// Ferma il timer tenendo il tempo che manca.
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

  /// Riporta la fase corrente all'inizio, in pausa. Il giro resta com'è.
  void reset() {
    _running = false;
    _deadline = null;
    _remaining = total;
  }

  /// Passa alla fase successiva. Una sessione di focus saltata non conta
  /// come completata; se il timer stava correndo, il nuovo parte subito.
  void skip(DateTime now) {
    final runNext = _running;
    _advance(at: now, countFocus: false, runNext: runNext);
  }

  /// Fa scorrere il timer fino a [now], chiudendo anche più fasi se nel
  /// frattempo sono scadute (schermo spento, video a tutto schermo).
  void tick(DateTime now) {
    if (!_running || _deadline == null) return;
    var guard = 0;
    while (!now.isBefore(_deadline!) && guard++ < 10000) {
      final finishedAt = _deadline!;
      _advance(at: finishedAt, countFocus: true, runNext: _settings.autoStart);
      if (!_running) break;
    }
    if (_running) {
      final left = _deadline!.difference(now);
      _remaining = left.isNegative ? Duration.zero : left;
    }
  }

  /// Applica nuove durate: la fase corrente riparte da capo, in pausa.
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

/// "25:00", "04:59": i secondi si arrotondano per eccesso, così il display
/// mostra "25:00" appena avviato e "00:01" nell'ultimo secondo.
String formatPomodoroClock(Duration left) {
  final millis = left.inMilliseconds;
  final seconds = millis <= 0 ? 0 : (millis / 1000).ceil();
  final m = seconds ~/ 60;
  final s = seconds % 60;
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

/// Il timer Pomodoro a schermo: anello del tempo, fase, pallini del giro e
/// i tre comandi (ricomincia, avvia/pausa, salta).
class PomodoroWidget extends StatefulWidget {
  const PomodoroWidget({super.key, required this.w, this.now});

  final DashboardWidgetContext w;

  /// L'orologio da usare; nei test è finto, sul pannello è quello di sistema.
  final DateTime Function()? now;

  @override
  State<PomodoroWidget> createState() => _PomodoroWidgetState();
}

/// I timer in memoria, per id del widget: il pannello smonta i tile delle
/// pagine che non si vedono (e le fa girare da sole), ma un Pomodoro deve
/// continuare a scorrere e ritrovarsi dov'era quando la pagina torna.
class _PomodoroMemory {
  static final Map<String, PomodoroClock> clocks = {};
}

class _PomodoroWidgetState extends State<PomodoroWidget>
    with PauseWhenHidden, ShownTimers {
  late PomodoroClock _clock;
  Timer? _ticker;

  DateTime _now() => (widget.now ?? DateTime.now)();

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
      // Recupera il tempo passato mentre il tile non c'era.
      _clock.tick(_now());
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
    if (id != old.w.config.id) {
      // The tile was handed another widget's configuration.
      _stopTicker();
      _clock = _PomodoroMemory.clocks.putIfAbsent(
        id,
        () => PomodoroClock(_readSettings(widget.w)),
      );
      return;
    }
    final next = _readSettings(widget.w);
    if (next != _clock.settings) {
      _stopTicker();
      _clock.updateSettings(next);
    }
  }

  @override
  void dispose() {
    // The clock stays in [_PomodoroMemory]; only the ticker goes.
    _stopTicker();
    super.dispose();
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = everyWhileShown(const Duration(milliseconds: 250), _onTick);
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  void _onTick() {
    if (!mounted) return;
    final wasRunning = _clock.running;
    _clock.tick(_now());
    if (wasRunning && !_clock.running) _stopTicker();
    setState(() {});
  }

  void _toggle() {
    setState(() {
      if (_clock.running) {
        _clock.pause(_now());
        _stopTicker();
      } else {
        _clock.start(_now());
        _startTicker();
      }
    });
  }

  void _reset() {
    setState(() {
      _clock.reset();
      _stopTicker();
    });
  }

  void _skip() {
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
    final label = tileCased(
      t,
      switch (clock.phase) {
        PomodoroPhase.focus => 'Focus',
        PomodoroPhase.shortBreak => 'Pausa breve',
        PomodoroPhase.longBreak => 'Pausa lunga',
      },
    );
    final status = clock.running
        ? 'In corso'
        : (clock.remaining == clock.total ? 'Pronto' : 'In pausa');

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

    final dots = _RoundDots(
      completed: clock.completed,
      rounds: clock.rounds,
      colour: colour,
      idle: t.textSecondary,
    );

    final controls = _Controls(
      running: clock.running,
      colour: colour,
      onToggle: _toggle,
      onReset: _reset,
      onSkip: _skip,
      theme: t,
    );

    return FitCanvas(
      designHeight: 100,
      maxScale: 3,
      builder: (context, size) {
        final wide = size.width >= size.height * 1.2;
        if (wide) {
          final side = math.min(size.height * 0.94, size.width * 0.5);
          return Row(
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
                    FittedBox(fit: BoxFit.scaleDown, child: phaseLabel),
                    const SizedBox(height: 3),
                    dots,
                    const Spacer(),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: controls,
                    ),
                  ],
                ),
              ),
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
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: AspectRatio(aspectRatio: 1, child: ring),
                ),
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(fit: BoxFit.scaleDown, child: controls),
          ],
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

/// L'anello del tempo che scende, con al centro i minuti e lo stato.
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

/// Un pallino per sessione del giro: pieni quelle fatte, un cerchio quella
/// in corso, spenti quelli che mancano.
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
      label: 'Sessione $completed di $rounds',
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

/// I tre comandi del timer, in unità del canvas (altezza 21).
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
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _RoundIconButton(
          key: const ValueKey('pomodoro-reset'),
          icon: Icons.replay_rounded,
          label: 'Ricomincia',
          colour: theme.textSecondary,
          onTap: onReset,
        ),
        const SizedBox(width: 5),
        Semantics(
          button: true,
          label: running ? 'Metti in pausa' : 'Avvia',
          child: GestureDetector(
            key: const ValueKey('pomodoro-toggle'),
            behavior: HitTestBehavior.opaque,
            onTap: onToggle,
            child: Container(
              width: 38,
              height: 21,
              decoration: BoxDecoration(
                color: colour,
                borderRadius:
                    radius >= 50 ? BorderRadius.circular(10.5) : BorderRadius.zero,
              ),
              alignment: Alignment.center,
              child: Icon(
                running ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 15,
                color: inkOn(colour),
              ),
            ),
          ),
        ),
        const SizedBox(width: 5),
        _RoundIconButton(
          key: const ValueKey('pomodoro-skip'),
          icon: Icons.skip_next_rounded,
          label: 'Salta alla fase successiva',
          colour: theme.textSecondary,
          onTap: onSkip,
        ),
      ],
    );
  }
}

class _RoundIconButton extends StatelessWidget {
  const _RoundIconButton({
    super.key,
    required this.icon,
    required this.label,
    required this.colour,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color colour;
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
          width: 21,
          height: 21,
          child: Icon(icon, size: 13, color: colour),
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
      'Timer Pomodoro: sessioni di lavoro con pause brevi e una pausa lunga '
      'ogni giro. Tocca per avviare, mettere in pausa o saltare.',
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
      help: 'Quanto dura una sessione di lavoro.',
    ),
    WidgetOption(
      key: 'shortBreakMinutes',
      label: 'Short break (minutes)',
      kind: OptionKind.number,
      defaultValue: 5,
      help: 'La pausa dopo ogni sessione.',
    ),
    WidgetOption(
      key: 'longBreakMinutes',
      label: 'Long break (minutes)',
      kind: OptionKind.number,
      defaultValue: 15,
      help: 'La pausa dopo l’ultima sessione del giro.',
    ),
    WidgetOption(
      key: 'rounds',
      label: 'Sessions before a long break',
      kind: OptionKind.number,
      defaultValue: 4,
      help: 'Quante sessioni di focus prima della pausa lunga.',
    ),
    WidgetOption(
      key: 'autoStart',
      label: 'Start the next phase automatically',
      kind: OptionKind.boolean,
      defaultValue: true,
      help: 'Se spento, a fine fase il timer si ferma e aspetta il tocco.',
    ),
  ],
  preview: const [
    PreviewLine('Focus', scale: 0.12, accent: true, centre: true),
    PreviewLine('25:00', scale: 0.36, centre: true),
    PreviewLine('Pronto · 1 di 4', scale: 0.09, muted: true, centre: true),
  ],
  build: (context, w) => PomodoroWidget(w: w),
);

/// What this add-on brings: the panel registers each of these.
final widgetTypes = <DashboardWidgetType>[pomodoroWidgetType];

/// For the editor's single-file Custom widget upload.
final widgetType = pomodoroWidgetType;
