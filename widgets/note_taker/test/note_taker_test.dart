import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_canvas/dashboard/dashboard_model.dart';
import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/note_taker/meeting.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/note_taker/note_pages.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/note_taker/note_store.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/note_taker/note_taker_service.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/note_taker/note_tile.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/note_taker/note_voice.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/note_taker/note_writer.dart';
import 'package:home_canvas/services/computer_power.dart';
import 'package:home_canvas/services/link_outbox.dart';
import 'package:home_canvas/services/meeting_recorder.dart';

/// The recorder's program, played by the test.
class _Worker {
  StreamController<String> out = StreamController<String>();
  final told = <Map<String, Object?>>[];

  void say(String event, [Map<String, Object?> more = const {}]) =>
      out.add(jsonEncode({'event': event, ...more}));

  Future<MeetingWorker> open(List<String> args) async {
    out = StreamController<String>();
    return MeetingWorker(
      lines: out.stream,
      send: told.add,
      kill: () => out.close(),
    );
  }
}

/// The AI, played by the test: whether it is there, and the notes it
/// writes.
class _Writer extends NoteWriter {
  _Writer(super.server, this.ai);

  final _Ai ai;

  @override
  Future<AiCheck> check() async {
    ai.checks++;
    return ai.there;
  }

  @override
  Future<MeetingNotes> write(Meeting meeting) async {
    if (ai.there != AiCheck.ready) throw const AiProblem('gone');
    ai.wrote.add(meeting.transcript());
    return const MeetingNotes(
      title: 'Boiler service',
      summary: 'Speaker 2 will book the boiler service.',
      actions: [MeetingAction(who: 'Speaker 2', what: 'Ring the engineer')],
    );
  }
}

class _Ai {
  AiCheck there = AiCheck.ready;
  int checks = 0;
  final wrote = <String>[];
}

HeardLine _line(int id, double start, String text, [int? speaker]) =>
    HeardLine(id: id, start: start, end: start + 2, text: text, speaker: speaker);

void main() {
  group('the notes', () {
    test('from what a model answers; nothing without a summary', () {
      final notes = MeetingNotes.fromJson({
        'title': ' Boiler ',
        'summary': 'It was booked.',
        'key_points': ['One', '', 3],
        'decisions': [],
        'actions': [
          {'who': 'Sam', 'what': 'Ring them', 'when': 'Monday'},
          'Buy a radiator key',
          {'who': 'Sam'},
        ],
        'questions': null,
      })!;
      expect(notes.title, 'Boiler');
      expect(notes.keyPoints, ['One']);
      expect([for (final a in notes.actions) (a.who, a.what, a.when)], [
        ('Sam', 'Ring them', 'Monday'),
        ('', 'Buy a radiator key', ''),
      ]);
      expect(MeetingNotes.fromJson({'title': 'x', 'summary': ' '}), isNull);
    });

    test('found in what a model wrote around them', () {
      expect(
        NoteWriter.notesIn(
          '<think>hmm {not this}</think>\n```json\n{"summary": "s"}\n```',
        ),
        {'summary': 's'},
      );
      expect(NoteWriter.notesIn('no notes here'), isNull);
    });
  });

  group('a meeting', () {
    Meeting meeting() => Meeting(
      id: '20261205-1032-abcd1234',
      started: DateTime(2026, 12, 5, 10, 32),
      length: const Duration(minutes: 24),
      speakers: 2,
      lines: [
        _line(0, 1, 'The boiler is due.', 0),
        _line(1, 4, 'Next month.', 0),
        _line(2, 3725, 'I will ring them.', 1),
      ],
      names: {1: 'Sam'},
    );

    test('reads a turn at a time, by name where one was given', () {
      expect(
        meeting().transcript(),
        '[00:01] Speaker 1: The boiler is due. Next month.\n'
        '[1:02:05] Sam: I will ring them.',
      );
    });

    test('keeps everything through JSON', () {
      final m = meeting()
        ..notes = const MeetingNotes(title: 'T', summary: 'S')
        ..stage = MeetingStage.done
        ..exported = '/notes/x.md';
      final back = Meeting.fromJson(jsonDecode(jsonEncode(m.toJson())))!;
      expect(back.id, m.id);
      expect(back.started, m.started);
      expect(back.length, m.length);
      expect(back.names, {1: 'Sam'});
      expect(back.notes?.title, 'T');
      expect(back.stage, MeetingStage.done);
      expect(back.exported, '/notes/x.md');
      expect(back.transcript(), m.transcript());
      expect(Meeting.fromJson({...m.toJson(), 'id': '../../etc'}), isNull);
    });

    test('as Markdown: the notes, the actions as boxes, then the words', () {
      final m = meeting()
        ..notes = const MeetingNotes(
          title: 'Boiler',
          summary: 'Booked.',
          actions: [MeetingAction(who: 'Sam', what: 'Ring', when: 'Monday')],
        );
      final md = m.markdown();
      expect(md, startsWith('# Boiler\n'));
      expect(md, contains('- [ ] **Sam**: Ring (Monday)'));
      expect(md, contains('[1:02:05] Sam: I will ring them.'));
      expect(md, isNot(contains('## Decisions')));
      expect(NoteStore.fileName(m), '2026-12-05 1032 Boiler.md');
    });

    test('a long one goes to the AI in parts, broken between lines', () {
      final lines = [
        for (var i = 0; i < 300; i++) _line(i, i * 3.0, 'x' * 500),
      ];
      final parts = NoteWriter.split(lines);
      expect(parts.length, greaterThan(1));
      expect(parts.expand((p) => p).length, 300);
      for (final p in parts) {
        expect(
          p.fold<int>(0, (n, l) => n + l.text.length + 24),
          lessThanOrEqualTo(NoteWriter.partLength),
        );
      }
    });
  });

  group('the AI server', () {
    late HttpServer server;
    final asked = <Map<String, Object?>>[];
    String? auth;

    setUp(() async {
      // A widget test's binding answers every request with a 400 itself;
      // these are for a real server.
      HttpOverrides.global = null;
      asked.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        auth = r.headers.value('authorization');
        if (r.uri.path == '/v1/models') {
          r.response.write(jsonEncode({
            'data': [
              {'id': 'qwen3.5-9b'},
            ],
          }));
        } else if (r.uri.path == '/v1/chat/completions') {
          final body = jsonDecode(await utf8.decodeStream(r));
          asked.add(body as Map<String, Object?>);
          r.response.write(jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({
                    'title': 'Part ${asked.length}',
                    'summary': 'Said ${asked.length}.',
                    'key_points': [],
                    'decisions': [],
                    'actions': [],
                    'questions': [],
                  }),
                },
              },
            ],
          }));
        } else {
          r.response.statusCode = 404;
        }
        await r.response.close();
      });
    });

    tearDown(() => server.close(force: true));

    NoteWriter writer({String model = 'qwen3.5-9b'}) => NoteWriter(
      AiServer(
        url: 'http://127.0.0.1:${server.port}/v1/',
        key: 'sekrit',
        model: model,
      ),
    );

    test('is checked for, and for its model, with the key', () async {
      expect(await writer().check(), AiCheck.ready);
      expect(auth, 'Bearer sekrit');
      expect(await writer(model: 'other').check(), AiCheck.noModel);
      final nobody = NoteWriter(
        const AiServer(url: 'http://127.0.0.1:9/v1', model: 'm'),
      );
      expect(await nobody.check(), AiCheck.unreachable);
    });

    test('is asked for notes in the schema, without thinking', () async {
      final m = Meeting(
        id: '20261205-1032-abcd1234',
        started: DateTime(2026, 12, 5, 10, 32),
        lines: [_line(0, 1, 'Hello.')],
      );
      final notes = await writer().write(m);
      expect(notes.title, 'Part 1');
      final body = asked.single;
      expect(body['model'], 'qwen3.5-9b');
      // No JSON grammar: llama.cpp held to one can run on writing spaces.
      expect(body.containsKey('response_format'), isFalse);
      expect(body['max_tokens'], 3000);
      expect(body['chat_template_kwargs'], {'enable_thinking': false});
      final user = ((body['messages'] as List).last as Map)['content'];
      expect(user, contains('Saturday 5 December 2026, 10:32'));
      expect(user, contains('Sunday 6 December, Monday 7 December, '));
      expect(user, contains('[00:01] Hello.'));
    });

    test('a long meeting is noted in parts, then put together', () async {
      final m = Meeting(
        id: '20261205-1032-abcd1234',
        started: DateTime(2026, 12, 5, 10, 32),
        lines: [for (var i = 0; i < 300; i++) _line(i, i * 3.0, 'x' * 500)],
      );
      final parts = NoteWriter.split(m.lines).length;
      final notes = await writer().write(m);
      expect(asked.length, parts + 1);
      expect(notes.title, 'Part ${parts + 1}');
      final last = ((asked.last['messages'] as List).last as Map)['content'];
      expect(last, contains('Notes of the $parts parts'));
    });
  });

  group('by voice', () {
    test('what starts and stops it, and what does not', () {
      for (final s in [
        'Take notes.',
        'start taking notes',
        'take the meeting notes please',
        'take minutes',
        'start the note taker',
        'record the meeting',
      ]) {
        expect(NoteVoice.command(s), NoteCommand.start, reason: s);
      }
      for (final s in [
        'Stop taking notes.',
        'stop the notes',
        'end the meeting',
        'stop recording',
        'finish the note taker',
      ]) {
        expect(NoteVoice.command(s), NoteCommand.stop, reason: s);
      }
      for (final s in [
        'stop',
        'stop the music',
        'take a note',
        'show my notes',
        'stop the timer',
        'next page',
      ]) {
        expect(NoteVoice.command(s), isNull, reason: s);
      }
    });
  });

  group('taking notes', () {
    late Directory dir;
    late _Worker worker;
    late MeetingRecorder recorder;
    late NoteStore store;
    late _Ai ai;
    late DateTime now;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('note_taker_test');
      worker = _Worker();
      now = DateTime(2026, 12, 5, 10, 32);
      recorder = MeetingRecorder(open: worker.open, clock: () => now);
      store = NoteStore(
        folder: '${dir.path}/meetings',
        settingsFile: '${dir.path}/note_taker.json',
      );
      ai = _Ai();
    });

    final made = <NoteTaker>[];

    tearDown(() async {
      // Their clocks and retries stop, so the test run can end.
      for (final t in made) {
        t.dispose();
      }
      made.clear();
      await recorder.cancel();
      await store.flush();
      dir.deleteSync(recursive: true);
    });

    NoteTaker taker({ComputerPower? power, String wake = ''}) {
      final t = NoteTaker(
        recorder: recorder,
        store: store,
        settings: NoteSettings(
          server: 'http://ai.example/v1',
          folder: '${dir.path}/md',
          wake: wake,
        ),
        power: () => power,
        writer: (s) => _Writer(s, ai),
        clock: () => now,
        serverWait: const Duration(milliseconds: 50),
        serverPoll: const Duration(milliseconds: 1),
      );
      made.add(t);
      return t;
    }

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    /// Waits for [m]'s notes to be written, or given up on, and kept.
    Future<void> written(NoteTaker t, Meeting m) async {
      for (var i = 0; i < 200; i++) {
        if (t.doing(m) == null && m.stage != MeetingStage.writing) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await store.flush();
    }

    /// Records "boiler" by two voices and stops.
    Future<Meeting> meeting(NoteTaker t) async {
      expect(await t.start(), isTrue);
      worker
        ..say('ready')
        ..say('segment', {'id': 0, 'start': 1, 'end': 3, 'text': 'Boiler?'})
        ..say('segment', {'id': 1, 'start': 4, 'end': 6, 'text': 'I will.'});
      await settle();
      final m = t.current!;
      final stopping = t.stop();
      worker
        ..say('speakers', {
          'count': 2,
          'of': {'0': 0, '1': 1},
        })
        ..say('done', {'seconds': 1440});
      await stopping;
      await written(t, m);
      return m;
    }

    test('records, writes the notes, keeps them, and writes the file',
        () async {
      final t = taker();
      final m = await meeting(t);
      expect(m.stage, MeetingStage.done);
      expect(m.speakers, 2);
      expect(m.length, const Duration(minutes: 24));
      expect(ai.wrote.single, contains('Speaker 2: I will.'));
      final md = File('${dir.path}/md/2026-12-05 1032 Boiler service.md');
      expect(md.existsSync(), isTrue);
      final kept = await t.store.load();
      expect(kept.single.notes?.title, 'Boiler service');
      // Private: conversations.
      final file = File('${dir.path}/meetings/${m.id}.json');
      expect(file.statSync().modeString(), 'rw-------');
    });

    test('a name given to a voice goes into the notes too', () async {
      final t = taker();
      final m = await meeting(t);
      await t.rename(m, 1, 'Sam');
      expect(m.notes!.summary, 'Sam will book the boiler service.');
      expect(m.notes!.actions.single.who, 'Sam');
      expect(m.transcript(), contains('Sam: I will.'));
    });

    test('the AI away: it waits, and is written once it is back', () async {
      ai.there = AiCheck.unreachable;
      final t = taker();
      final m = await meeting(t);
      expect(m.stage, MeetingStage.waiting);
      expect(m.problem, contains('isn’t answering'));
      ai.there = AiCheck.ready;
      await t.write(m);
      expect(m.stage, MeetingStage.done);
      await store.flush();
    });

    test('its computer asleep: woken, then written', () async {
      final outbox = LinkOutbox(
        senders: () => ['PC'],
        clock: () => now,
        persist: false,
      );
      final woken = <String>[];
      final power = ComputerPower(
        outbox,
        wake: (mac, host) async {
          woken.add(mac);
          // It comes a little later, and its server with it.
          now = now.add(const Duration(seconds: 30));
          ai.there = AiCheck.ready;
          unawaited(
            outbox.poll(
              sender: 'PC',
              publicKey: List<int>.filled(32, 1),
              name: 'study',
              kind: 'computer',
              after: 0,
              address: InternetAddress('192.168.1.20'),
              wakeMac: '00:00:5e:00:53:01',
              can: const {'shutdown'},
            ),
          );
          return true;
        },
        wakeWait: const Duration(seconds: 2),
      );
      // Paired, seen once, then asleep.
      final first = outbox.poll(
        sender: 'PC',
        publicKey: List<int>.filled(32, 1),
        name: 'study',
        kind: 'computer',
        after: 0,
        address: InternetAddress('192.168.1.20'),
        wakeMac: '00:00:5e:00:53:01',
        can: const {'shutdown'},
      );
      await first;
      now = now.add(const Duration(hours: 1));
      expect(outbox.isHere(outbox.devices.single), isFalse);

      ai.there = AiCheck.unreachable;
      final t = taker(power: power, wake: 'study');
      final m = await meeting(t);
      expect(woken, ['00:00:5e:00:53:01']);
      expect(m.stage, MeetingStage.done);
    });

    test('stops by itself after a quiet stretch', () async {
      final t = taker()..settings.quietMinutes = 10;
      await t.start();
      worker
        ..say('ready')
        ..say('segment', {'id': 0, 'start': 1, 'end': 3, 'text': 'Hello.'});
      await settle();
      now = now.add(const Duration(minutes: 5));
      t.checkTime();
      expect(worker.told, isEmpty);
      now = now.add(const Duration(minutes: 6));
      t.checkTime();
      expect(worker.told, [
        {'stop': true},
      ]);
    });

    test('nothing heard: nothing kept, and it says so', () async {
      final t = taker();
      await t.start();
      worker.say('ready');
      await settle();
      final stopping = t.stop();
      worker.say('done', {'seconds': 30});
      await stopping;
      expect(t.meetings, isEmpty);
      expect(t.notice, contains('Nothing was heard'));
    });

    test('a meeting the panel stopped partway is carried on with', () async {
      await store.save(
        Meeting(
          id: '20261205-0900-abcd1234',
          started: DateTime(2026, 12, 5, 9),
          lines: [_line(0, 1, 'Before the restart.')],
        ),
      );
      final t = taker();
      await t.load();
      final m = t.meetings.single;
      await written(t, m);
      expect(m.complete, isFalse);
      expect(m.stage, MeetingStage.done);
    });

    test('its pages: the list, a meeting, and its Markdown', () async {
      final t = taker();
      final m = await meeting(t);
      final pages = NotePages(t);
      expect(pages.index(), contains("fetch('live.json'"));
      final live = pages.live();
      expect(live['recording'], isFalse);
      final listed = (live['meetings'] as List).single as Map;
      expect(listed['id'], m.id);
      expect(listed['stage'], 'done');
      expect(listed['title'], 'Boiler service');
      // Escaped by the page as text, never put in as HTML.
      expect(pages.index(), contains('textContent'));
      final page = pages.page(m);
      expect(page, contains('Boiler service'));
      expect(page, contains('<b>Speaker 2</b>: Ring the engineer'));
      expect(pages.page(m..notes = const MeetingNotes(
        title: '<script>',
        summary: 'x',
      )), isNot(contains('<script>')));
    });
  });

  group('the tile', () {
    late Directory dir;
    late _Worker worker;
    late MeetingRecorder recorder;
    late NoteTaker taker;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('note_tile_test');
      worker = _Worker();
      recorder = MeetingRecorder(open: worker.open);
      taker = NoteTaker(
        recorder: recorder,
        store: NoteStore(
          folder: '${dir.path}/m',
          settingsFile: '${dir.path}/s.json',
        ),
        settings: NoteSettings(),
        writer: (s) => _Writer(s, _Ai()),
      );
    });

    tearDown(() => dir.deleteSync(recursive: true));

    Future<void> show(WidgetTester tester, Size size) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: NoteTile(
                taker: taker,
                w: DashboardWidgetContext(
                  config: DashboardWidgetConfig(
                    id: 'w',
                    type: 'note_taker',
                    x: 0,
                    y: 0,
                    width: 3,
                    height: 2,
                  ),
                  theme: kBuiltInThemes.first,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('offers to take notes, then shows it is', (tester) async {
      for (final size in const [Size(520, 260), Size(300, 200)]) {
        await show(tester, size);
        expect(find.text('Take notes'), findsOneWidget);
      }
      await tester.tap(find.byIcon(Icons.mic_rounded));
      await tester.pump();
      worker
        ..say('ready')
        ..say('segment', {'id': 0, 'start': 1, 'end': 3, 'text': 'Hello.'});
      await tester.pump();
      await tester.pump();
      expect(find.text('Taking notes'), findsOneWidget);
      expect(find.text('Hello.'), findsOneWidget);
      expect(find.text('Stop'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      taker.dispose();
      await tester.runAsync(recorder.cancel);
    });
  });
}
