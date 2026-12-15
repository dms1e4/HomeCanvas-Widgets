import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:home_canvas/dashboard/dashboard_model.dart';
import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/pomodoro/pomodoro.dart';
import 'package:home_canvas/services/config_service.dart';
import 'package:home_canvas/services/dashboard_service.dart';
import 'package:home_canvas/services/timer_sounds.dart';

PomodoroClock makeClock({
  int focus = 25,
  int short = 5,
  int long = 15,
  int rounds = 4,
  bool autoStart = true,
}) => PomodoroClock(
  PomodoroSettings(
    focus: Duration(minutes: focus),
    shortBreak: Duration(minutes: short),
    longBreak: Duration(minutes: long),
    rounds: rounds,
    autoStart: autoStart,
  ),
);

final start = DateTime(2026, 1, 1, 9);

/// A TimerSounds that records what it is asked to play, without an audio
/// device or any files.
class FakeTimerSounds extends TimerSounds {
  FakeTimerSounds()
    : super(
        uploadDir: '/tmp/pomodoro-test-sounds',
        cacheDir: '/tmp/pomodoro-test-sounds-cache',
      );

  final played = <({String sound, double volume})>[];
  int stops = 0;
  bool hold = false;
  Completer<void>? _ringing;

  @override
  Future<void> play(String id, {double volume = 100}) async {
    played.add((sound: id, volume: volume));
    if (!hold) return;
    _ringing = Completer<void>();
    await _ringing!.future;
  }

  @override
  Future<void> stop() async {
    stops++;
    final ringing = _ringing;
    if (ringing != null && !ringing.isCompleted) ringing.complete();
  }
}

void main() {
  group('PomodoroClock', () {
    test('starts ready on a full focus session', () {
      final c = makeClock();
      expect(c.phase, PomodoroPhase.focus);
      expect(c.remaining, const Duration(minutes: 25));
      expect(c.total, const Duration(minutes: 25));
      expect(c.running, isFalse);
      expect(c.completed, 0);
      expect(c.progress, 1.0);
      expect(formatPomodoroClock(c.remaining), '25:00');
    });

    test('runs, pauses on the time left and resumes', () {
      final c = makeClock();
      c.start(start);
      expect(c.running, isTrue);
      c.tick(start.add(const Duration(seconds: 61)));
      expect(formatPomodoroClock(c.remaining), '23:59');
      expect(c.progress, closeTo((25 * 60 - 61) / (25 * 60), 1e-9));

      c.pause(start.add(const Duration(seconds: 61)));
      expect(c.running, isFalse);
      // Time passing while paused does nothing.
      c.tick(start.add(const Duration(minutes: 20)));
      expect(formatPomodoroClock(c.remaining), '23:59');

      c.start(start.add(const Duration(minutes: 20)));
      c.tick(start.add(const Duration(minutes: 21)));
      expect(formatPomodoroClock(c.remaining), '22:59');
    });

    test('a finished focus starts the short break and counts the session', () {
      final c = makeClock();
      c.start(start);
      c.tick(start.add(const Duration(minutes: 25)));
      expect(c.phase, PomodoroPhase.shortBreak);
      expect(c.running, isTrue);
      expect(c.remaining, const Duration(minutes: 5));
      expect(c.completed, 1);

      c.tick(start.add(const Duration(minutes: 30)));
      expect(c.phase, PomodoroPhase.focus);
      expect(c.running, isTrue);
      expect(c.remaining, const Duration(minutes: 25));
      expect(c.completed, 1);
    });

    test('every fourth completed focus leads to the long break', () {
      final c = makeClock();
      var now = start;
      c.start(now);
      for (var i = 0; i < 3; i++) {
        now = now.add(const Duration(minutes: 25));
        c.tick(now);
        expect(
          c.phase,
          PomodoroPhase.shortBreak,
          reason: 'after focus ${i + 1}',
        );
        expect(c.completed, i + 1);
        now = now.add(const Duration(minutes: 5));
        c.tick(now);
        expect(c.phase, PomodoroPhase.focus);
      }
      now = now.add(const Duration(minutes: 25));
      c.tick(now);
      expect(c.phase, PomodoroPhase.longBreak);
      expect(c.completed, 4);
      expect(c.remaining, const Duration(minutes: 15));
      expect(c.running, isTrue);

      now = now.add(const Duration(minutes: 15));
      c.tick(now);
      expect(c.phase, PomodoroPhase.focus);
      expect(c.completed, 0);
      expect(c.running, isTrue);
    });

    test('with autoStart off the next phase waits for a tap', () {
      final c = makeClock(autoStart: false);
      c.start(start);
      c.tick(start.add(const Duration(minutes: 25)));
      expect(c.phase, PomodoroPhase.shortBreak);
      expect(c.running, isFalse);
      expect(c.remaining, const Duration(minutes: 5));
      expect(c.completed, 1);

      // Even much later it stays put.
      c.tick(start.add(const Duration(hours: 3)));
      expect(c.phase, PomodoroPhase.shortBreak);
      expect(c.remaining, const Duration(minutes: 5));

      c.start(start.add(const Duration(hours: 3)));
      c.tick(start.add(const Duration(hours: 3, minutes: 5)));
      expect(c.phase, PomodoroPhase.focus);
      expect(c.running, isFalse);
    });

    test('a skipped focus does not count and running stays running', () {
      final c = makeClock();
      c.start(start);
      c.skip(start.add(const Duration(minutes: 2)));
      expect(c.phase, PomodoroPhase.shortBreak);
      expect(c.running, isTrue);
      expect(c.completed, 0);
      expect(c.remaining, const Duration(minutes: 5));

      c.skip(start.add(const Duration(minutes: 3)));
      expect(c.phase, PomodoroPhase.focus);
      expect(c.running, isTrue);
      expect(c.remaining, const Duration(minutes: 25));

      // A full break skipped resets the cycle even if it was the long one.
      final d = makeClock();
      d.start(start);
      var now = start;
      for (var i = 0; i < 4; i++) {
        now = now.add(const Duration(minutes: 25));
        d.tick(now);
        now = now.add(const Duration(minutes: 5));
        if (i < 3) d.tick(now);
      }
      expect(d.phase, PomodoroPhase.longBreak);
      expect(d.completed, 4);
      d.skip(now);
      expect(d.phase, PomodoroPhase.focus);
      expect(d.completed, 0);
      expect(d.running, isTrue);
    });

    test('skip while idle lands on the next phase, idle', () {
      final c = makeClock();
      c.skip(start);
      expect(c.phase, PomodoroPhase.shortBreak);
      expect(c.running, isFalse);
      expect(c.remaining, const Duration(minutes: 5));
      c.skip(start);
      expect(c.phase, PomodoroPhase.focus);
      expect(c.running, isFalse);
    });

    test('a long absence catches up through several phases', () {
      final c = makeClock();
      c.start(start);
      // 25 focus + 5 break, then 10 minutes into the second focus.
      c.tick(start.add(const Duration(minutes: 40)));
      expect(c.phase, PomodoroPhase.focus);
      expect(c.running, isTrue);
      expect(c.completed, 1);
      expect(c.remaining, const Duration(minutes: 15));

      // Through the second focus and 1 minute into the following break.
      c.tick(start.add(const Duration(minutes: 56)));
      expect(c.phase, PomodoroPhase.shortBreak);
      expect(c.completed, 2);
      expect(c.remaining, const Duration(minutes: 4));
    });

    test('a long absence with autoStart off stops at the next phase', () {
      final c = makeClock(autoStart: false);
      c.start(start);
      c.tick(start.add(const Duration(hours: 2)));
      expect(c.phase, PomodoroPhase.shortBreak);
      expect(c.running, isFalse);
      expect(c.remaining, const Duration(minutes: 5));
    });

    test('reset restarts the current phase in pause and keeps the round', () {
      final c = makeClock();
      c.start(start);
      c.tick(start.add(const Duration(minutes: 25)));
      expect(c.phase, PomodoroPhase.shortBreak);
      expect(c.completed, 1);
      c.tick(start.add(const Duration(minutes: 28)));
      expect(c.remaining, const Duration(minutes: 2));

      c.reset();
      expect(c.phase, PomodoroPhase.shortBreak);
      expect(c.running, isFalse);
      expect(c.remaining, const Duration(minutes: 5));
      expect(c.completed, 1);
    });

    test('new settings stop the timer and apply the new durations', () {
      final c = makeClock();
      c.start(start);
      c.tick(start.add(const Duration(minutes: 10)));
      c.updateSettings(
        const PomodoroSettings(
          focus: Duration(minutes: 50),
          shortBreak: Duration(minutes: 10),
          longBreak: Duration(minutes: 20),
          rounds: 2,
          autoStart: false,
        ),
      );
      expect(c.running, isFalse);
      expect(c.phase, PomodoroPhase.focus);
      expect(c.remaining, const Duration(minutes: 50));
      expect(c.total, const Duration(minutes: 50));
      expect(c.rounds, 2);
      c.start(start);
      var now = start.add(const Duration(minutes: 50));
      c.tick(now);
      expect(c.phase, PomodoroPhase.shortBreak);
      expect(c.completed, 1);
      expect(c.remaining, const Duration(minutes: 10));
      // autoStart is off now: the short break waits, then the second focus.
      c.start(now);
      now = now.add(const Duration(minutes: 10));
      c.tick(now);
      expect(c.phase, PomodoroPhase.focus);
      expect(c.running, isFalse);
      c.start(now);
      now = now.add(const Duration(minutes: 50));
      c.tick(now);
      expect(c.phase, PomodoroPhase.longBreak);
      expect(c.completed, 2);
      expect(c.remaining, const Duration(minutes: 20));
    });

    test('finished counts phases that ran out, not skipped ones', () {
      final c = makeClock();
      expect(c.finished, 0);
      c.start(start);
      c.tick(start.add(const Duration(minutes: 25)));
      expect(c.finished, 1);
      // Skip the short break at minute 27; the next focus ends at minute 52.
      c.skip(start.add(const Duration(minutes: 27)));
      expect(c.finished, 1);
      c.tick(start.add(const Duration(minutes: 52)));
      expect(c.finished, 2);
    });

    test('format shows mm:ss, rounding the last part-second up', () {
      expect(formatPomodoroClock(const Duration(minutes: 25)), '25:00');
      expect(
        formatPomodoroClock(const Duration(minutes: 1, seconds: 1)),
        '01:01',
      );
      expect(formatPomodoroClock(const Duration(seconds: 9)), '00:09');
      expect(formatPomodoroClock(const Duration(milliseconds: 1)), '00:01');
      expect(formatPomodoroClock(const Duration(milliseconds: 1500)), '00:02');
      expect(formatPomodoroClock(Duration.zero), '00:00');
      expect(formatPomodoroClock(const Duration(seconds: -3)), '00:00');
      expect(formatPomodoroClock(const Duration(minutes: 90)), '90:00');
    });
  });

  group('Pomodoro widget', () {
    var nextId = 0;

    Future<void> showTile(
      WidgetTester tester, {
      String? id,
      String? slotKey,
      Map<String, dynamic> options = const {},
      Size size = const Size(420, 240),
      DateTime Function()? now,
      Future<void> Function(String sound)? playSound,
      Future<void> Function()? stopSound,
      ConfigService? configService,
      DashboardService? dashboardService,
    }) {
      final wid = id ?? 'p${nextId++}';
      final app = MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: PomodoroWidget(
                key: ValueKey(slotKey ?? wid),
                w: DashboardWidgetContext(
                  config: DashboardWidgetConfig(
                    id: wid,
                    type: 'pomodoro',
                    x: 0,
                    y: 0,
                    width: 3,
                    height: 2,
                    options: Map.of(options),
                  ),
                  theme: kBuiltInThemes.first,
                ),
                now: now,
                playSound: playSound,
                stopSound: stopSound,
              ),
            ),
          ),
        ),
      );
      if (configService == null) return tester.pumpWidget(app);
      return tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ConfigService>.value(value: configService),
            ChangeNotifierProvider<DashboardService>.value(
              value: dashboardService!,
            ),
          ],
          child: app,
        ),
      );
    }

    Future<void> close(WidgetTester tester) =>
        tester.pumpWidget(const SizedBox());

    Future<void> tapKey(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump();
    }

    testWidgets('shows focus, 25:00 and ready', (tester) async {
      await showTile(tester);
      expect(find.text('25:00'), findsOneWidget);
      expect(find.text('Focus'), findsOneWidget);
      expect(find.text('Ready'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('reads its durations and rounds from the options', (
      tester,
    ) async {
      await showTile(
        tester,
        options: {
          'focusMinutes': 50,
          'shortBreakMinutes': 10,
          'longBreakMinutes': 30,
          'rounds': 3,
          'autoStart': false,
        },
      );
      expect(find.text('50:00'), findsOneWidget);

      await tapKey(tester, 'pomodoro-skip');
      expect(find.text('Short break'), findsOneWidget);
      expect(find.text('10:00'), findsOneWidget);
      expect(find.text('Ready'), findsOneWidget);

      await tapKey(tester, 'pomodoro-skip');
      expect(find.text('Focus'), findsOneWidget);
      await close(tester);
    });

    testWidgets('starts, counts down, pauses and keeps the time paused', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      await showTile(tester, now: () => now);
      await tapKey(tester, 'pomodoro-toggle');
      expect(find.text('Running'), findsOneWidget);

      now = now.add(const Duration(seconds: 61));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('23:59'), findsOneWidget);

      await tapKey(tester, 'pomodoro-toggle');
      expect(find.text('Paused'), findsOneWidget);
      expect(find.text('23:59'), findsOneWidget);

      now = now.add(const Duration(minutes: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('23:59'), findsOneWidget);

      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('23:57'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      await close(tester);
    });

    testWidgets('reset brings the phase back to full and pauses', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      await showTile(tester, now: () => now);
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(seconds: 30));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('24:30'), findsOneWidget);

      await tapKey(tester, 'pomodoro-reset');
      expect(find.text('25:00'), findsOneWidget);
      expect(find.text('Ready'), findsOneWidget);

      // No ticker left behind: time passing changes nothing.
      now = now.add(const Duration(minutes: 2));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('25:00'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a finished focus moves to the short break by itself', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      await showTile(tester, now: () => now);
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 25));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Short break'), findsOneWidget);
      expect(find.text('05:00'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      await close(tester);
    });

    testWidgets('with autoStart off the break waits for a tap', (tester) async {
      var now = DateTime(2026, 1, 1, 9);
      await showTile(tester, options: {'autoStart': false}, now: () => now);
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 25));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Short break'), findsOneWidget);
      expect(find.text('05:00'), findsOneWidget);
      expect(find.text('Ready'), findsOneWidget);

      now = now.add(const Duration(minutes: 3));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('05:00'), findsOneWidget);

      // Tapping starts the break from its full length.
      await tapKey(tester, 'pomodoro-toggle');
      expect(find.text('Running'), findsOneWidget);
      await close(tester);
    });

    testWidgets('new options stop the running timer and reset the phase', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      await showTile(tester, id: 'reconfigured', now: () => now);
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 3));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('22:00'), findsOneWidget);

      await showTile(
        tester,
        id: 'reconfigured',
        options: {'focusMinutes': 50},
        now: () => now,
      );
      await tester.pump();
      expect(find.text('50:00'), findsOneWidget);
      expect(find.text('Ready'), findsOneWidget);
      await close(tester);
    });

    testWidgets('keeps running when its page goes away and comes back', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      await showTile(tester, id: 'kept', now: () => now);
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('24:00'), findsOneWidget);

      // The panel drops the tile of a page that is no longer on screen.
      await close(tester);
      now = now.add(const Duration(minutes: 4));

      await showTile(tester, id: 'kept', now: () => now);
      await tester.pump();
      expect(find.text('20:00'), findsOneWidget);
      expect(find.text('Focus'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);

      // And it is still ticking after coming back.
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('19:59'), findsOneWidget);
      await close(tester);
    });

    testWidgets('reflows without overflowing in a narrow tile', (tester) async {
      var now = DateTime(2026, 1, 1, 9);
      await showTile(tester, size: const Size(150, 150), now: () => now);
      expect(find.text('25:00'), findsOneWidget);
      expect(find.text('Focus'), findsOneWidget);
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('24:55'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('fits a large wide tile too', (tester) async {
      await showTile(tester, size: const Size(900, 300));
      expect(find.text('25:00'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('ticks once a second', (tester) async {
      var now = DateTime(2026, 1, 1, 9);
      await showTile(tester, id: 'tick-rate', now: () => now);
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('25:00'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('24:59'), findsOneWidget);
      await close(tester);
    });

    testWidgets('takes up the other clock when the tile is handed a new id', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      await showTile(tester, id: 'swap-a', slotKey: 'slot', now: () => now);
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('24:00'), findsOneWidget);

      // Same tile, now showing another widget's configuration and clock.
      await showTile(tester, id: 'swap-b', slotKey: 'slot', now: () => now);
      await tester.pump();
      expect(find.text('25:00'), findsOneWidget);
      expect(find.text('Ready'), findsOneWidget);
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('24:00'), findsOneWidget);

      // Handed back to the first: its clock ran on while hidden, catches up,
      // and its ticker starts again.
      now = now.add(const Duration(minutes: 1));
      await showTile(tester, id: 'swap-a', slotKey: 'slot', now: () => now);
      await tester.pump();
      expect(find.text('22:00'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('21:59'), findsOneWidget);
      await close(tester);
    });

    testWidgets('plays the chosen sound once when a phase runs out', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      final played = <String>[];
      var stops = 0;
      await showTile(
        tester,
        id: 'sound-once',
        options: {'sound': 'bell'},
        now: () => now,
        playSound: (sound) async => played.add(sound),
        stopSound: () async => stops++,
      );
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 25));
      await tester.pump(const Duration(seconds: 1));
      expect(played, ['bell']);
      expect(find.text('Short break'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);

      // Still the same phase one second later: no second sound.
      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(played, ['bell']);

      // The break ending plays again; skipping a phase does not.
      now = now.add(const Duration(minutes: 4, seconds: 59));
      await tester.pump(const Duration(seconds: 1));
      expect(played, ['bell', 'bell']);
      expect(find.text('Focus'), findsOneWidget);
      now = now.add(const Duration(minutes: 2));
      await tapKey(tester, 'pomodoro-skip');
      expect(played, ['bell', 'bell']);
      expect(stops, 0);
      await close(tester);
    });

    testWidgets('stays quiet with sound off', (tester) async {
      var now = DateTime(2026, 1, 1, 9);
      final played = <String>[];
      await showTile(
        tester,
        id: 'sound-off',
        options: {'sound': 'none'},
        now: () => now,
        playSound: (sound) async => played.add(sound),
      );
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 25));
      await tester.pump(const Duration(seconds: 1));
      expect(played, isEmpty);
      await close(tester);
    });

    testWidgets('any touch silences the sound without touching the timer', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      final played = <String>[];
      var stops = 0;
      final ringing = Completer<void>();
      await showTile(
        tester,
        id: 'sound-touch',
        now: () => now,
        playSound: (sound) async {
          played.add(sound);
          await ringing.future;
        },
        stopSound: () async {
          stops++;
          if (!ringing.isCompleted) ringing.complete();
        },
      );
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 25));
      await tester.pump(const Duration(seconds: 1));
      expect(played, ['chime']);
      expect(find.text('05:00'), findsOneWidget);

      await tester.tap(find.text('05:00'));
      await tester.pump();
      expect(stops, 1);
      expect(find.text('05:00'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);

      // Already silent: another touch does not stop anything again.
      await tester.tap(find.text('05:00'));
      await tester.pump();
      expect(stops, 1);
      await close(tester);
    });

    testWidgets('catches up in silence and sounds once when its page returns', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      final played = <String>[];
      await showTile(
        tester,
        id: 'sound-late',
        now: () => now,
        playSound: (sound) async => played.add(sound),
      );
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('24:00'), findsOneWidget);
      await close(tester);

      // Away past the focus (ends at 9:25) and the short break (ends 9:30),
      // ten minutes into the second focus.
      now = now.add(const Duration(minutes: 39));
      await showTile(
        tester,
        id: 'sound-late',
        now: () => now,
        playSound: (sound) async => played.add(sound),
      );
      await tester.pump();
      expect(played, ['chime']);
      expect(find.text('Focus'), findsOneWidget);
      expect(find.text('15:00'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);

      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(played, ['chime']);
      expect(find.text('14:59'), findsOneWidget);
      await close(tester);
    });

    testWidgets('sounds at the timers volume and respects Do Not Disturb', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      final config = ConfigService();
      config.config.shareInbox.timerVolume = 60;
      final dashboard = DashboardService(config);
      final sounds = FakeTimerSounds();
      dashboard.timerSounds = sounds;
      await showTile(
        tester,
        id: 'loud',
        now: () => now,
        configService: config,
        dashboardService: dashboard,
      );
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 25));
      await tester.pump(const Duration(seconds: 1));
      expect(sounds.played, [(sound: 'chime', volume: 60.0)]);
      await close(tester);

      var mutedNow = DateTime(2026, 1, 1, 9);
      final mutedConfig = ConfigService();
      mutedConfig.config.shareInbox
        ..timerVolume = 60
        ..dndMuted = true;
      final mutedDashboard = DashboardService(mutedConfig);
      final mutedSounds = FakeTimerSounds();
      mutedDashboard.timerSounds = mutedSounds;
      await showTile(
        tester,
        id: 'muted',
        now: () => mutedNow,
        configService: mutedConfig,
        dashboardService: mutedDashboard,
      );
      await tapKey(tester, 'pomodoro-toggle');
      mutedNow = mutedNow.add(const Duration(minutes: 25));
      await tester.pump(const Duration(seconds: 1));
      expect(mutedSounds.played, isEmpty);
      await close(tester);
    });

    testWidgets('a touch stops the panel sound player', (tester) async {
      var now = DateTime(2026, 1, 1, 9);
      final config = ConfigService();
      final dashboard = DashboardService(config);
      final sounds = FakeTimerSounds()..hold = true;
      dashboard.timerSounds = sounds;
      await showTile(
        tester,
        id: 'stop-player',
        now: () => now,
        configService: config,
        dashboardService: dashboard,
      );
      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(minutes: 25));
      await tester.pump(const Duration(seconds: 1));
      expect(sounds.played, hasLength(1));

      await tester.tap(find.text('05:00'));
      await tester.pump();
      expect(sounds.stops, 1);
      expect(find.text('Running'), findsOneWidget);
      await close(tester);
    });

    testWidgets('reset and skip are 48 by 48 beside a wider start button', (
      tester,
    ) async {
      var now = DateTime(2026, 1, 1, 9);
      await showTile(
        tester,
        id: 'layout-2x2',
        size: const Size(320, 300),
        now: () => now,
      );
      final reset = tester.getSize(
        find.byKey(const ValueKey('pomodoro-reset')),
      );
      final skip = tester.getSize(find.byKey(const ValueKey('pomodoro-skip')));
      final toggle = tester.getSize(
        find.byKey(const ValueKey('pomodoro-toggle')),
      );
      expect(reset, const Size(48, 48));
      expect(skip, const Size(48, 48));
      expect(toggle.height, greaterThanOrEqualTo(48));
      expect(toggle.width, greaterThan(reset.width));
      await tapKey(tester, 'pomodoro-toggle');
      expect(find.text('Running'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('controls stay touch-sized on a 3×2 tile', (tester) async {
      await showTile(tester, id: 'layout-3x2', size: const Size(480, 300));
      final reset = tester.getSize(
        find.byKey(const ValueKey('pomodoro-reset')),
      );
      final skip = tester.getSize(find.byKey(const ValueKey('pomodoro-skip')));
      final toggle = tester.getSize(
        find.byKey(const ValueKey('pomodoro-toggle')),
      );
      expect(reset, const Size(48, 48));
      expect(skip, const Size(48, 48));
      expect(toggle.height, greaterThanOrEqualTo(48));
      expect(toggle.width, greaterThan(48));
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('dots take their own line under the phase on a tall 2×3 tile', (
      tester,
    ) async {
      await showTile(tester, id: 'layout-2x3', size: const Size(320, 450));
      final phase = find.text('Focus');
      final dots = find.byKey(const ValueKey('pomodoro-dots'));
      expect(dots, findsOneWidget);
      expect(
        tester.getTopLeft(dots).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(phase).dy),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('pomodoro-reset'))),
        const Size(48, 48),
      );
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('dots stay beside the phase on a square 2×2 tile', (
      tester,
    ) async {
      await showTile(
        tester,
        id: 'layout-dots-square',
        size: const Size(320, 300),
      );
      final phase = find.text('Focus');
      final dots = find.byKey(const ValueKey('pomodoro-dots'));
      expect(
        tester.getTopLeft(dots).dy,
        lessThan(tester.getBottomLeft(phase).dy),
      );
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  });
}
