import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:home_canvas/dashboard/dashboard_model.dart';
import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/pomodoro/pomodoro.dart';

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
      Map<String, dynamic> options = const {},
      Size size = const Size(420, 240),
      DateTime Function()? now,
    }) {
      final wid = id ?? 'p${nextId++}';
      return tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: size.width,
                height: size.height,
                child: PomodoroWidget(
                  key: ValueKey(wid),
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
                ),
              ),
            ),
          ),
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
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('23:59'), findsOneWidget);

      await tapKey(tester, 'pomodoro-toggle');
      expect(find.text('Paused'), findsOneWidget);
      expect(find.text('23:59'), findsOneWidget);

      now = now.add(const Duration(minutes: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('23:59'), findsOneWidget);

      await tapKey(tester, 'pomodoro-toggle');
      now = now.add(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 250));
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
      await tester.pump(const Duration(milliseconds: 250));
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
      await tester.pump(const Duration(milliseconds: 250));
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
      await tester.pump(const Duration(milliseconds: 250));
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
      await tester.pump(const Duration(milliseconds: 250));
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
      await tester.pump(const Duration(milliseconds: 250));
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
      await tester.pump(const Duration(milliseconds: 250));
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
      await tester.pump(const Duration(milliseconds: 250));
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
  });
}
