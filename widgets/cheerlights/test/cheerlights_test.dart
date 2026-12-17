import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_canvas/dashboard/dashboard_model.dart';
import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/cheerlights/cheerlights.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/cheerlights/cheerlights_colours.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/cheerlights/cheerlights_feed.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/cheerlights/cheerlights_send.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/cheerlights/cheerlights_tile.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/cheerlights/cheerlights_voice.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/cheerlights/cheerlights_words.dart';
import 'package:home_canvas/services/bluesky_api.dart';
import 'package:home_canvas/services/config_service.dart';

/// One of the spec's files, copied beside these tests: here once the add-on
/// is built into the app, or in the add-on's own folder.
dynamic spec(String name) {
  final file = [
    'test/addons/cheerlights/$name',
    'widgets/cheerlights/test/$name',
  ].map(File.new).firstWhere((f) => f.existsSync());
  return jsonDecode(file.readAsStringSync());
}

CheerColour named(String name) => cheerColourNamed(name)!;

/// The ThingSpeak feed and the broker, as the tests say.
class _Source implements CheerSource {
  List<CheerChange> past = [];
  StreamController<(CheerColour, bool)>? broker;
  bool reachable = true;
  int histories = 0, lives = 0, closes = 0;

  @override
  Future<List<CheerChange>> history(int count) async {
    histories++;
    if (!reachable) throw const SocketException('down');
    return past;
  }

  @override
  Future<Stream<(CheerColour, bool)>?> live() async {
    lives++;
    if (!reachable) return null;
    broker = StreamController();
    return broker!.stream;
  }

  @override
  void close() => closes++;
}

/// Bluesky, as far as signing in and posting go.
class _Bluesky implements HttpClientAdapter {
  final asked = <({String url, Map<String, dynamic>? body, String? auth})>[];
  int signIn = 200;
  bool expireOnce = false;

  Iterable<Map<String, dynamic>> get posts =>
      asked.where((r) => r.url.endsWith('createRecord')).map((r) => r.body!);

  @override
  Future<ResponseBody> fetch(
    RequestOptions o,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final auth = o.headers['Authorization'] as String?;
    asked.add((
      url: o.uri.toString(),
      body: o.data is Map ? Map<String, dynamic>.from(o.data as Map) : null,
      auth: auth,
    ));
    ResponseBody json(Object body, [int status = 200]) =>
        ResponseBody.fromString(
          jsonEncode(body),
          status,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
    switch (o.uri.path) {
      case '/xrpc/com.atproto.server.createSession':
        if (signIn != 200) {
          return json({'error': 'AuthenticationRequired'}, signIn);
        }
        return json({
          'accessJwt': 'a1',
          'refreshJwt': 'r1',
          'did': 'did:plc:me',
          'handle': 'me.bsky.social',
          'didDoc': {
            'service': [
              {
                'id': '#atproto_pds',
                'serviceEndpoint': 'https://pds.example.com/',
              },
            ],
          },
        });
      case '/xrpc/com.atproto.server.refreshSession':
        return json({
          'accessJwt': 'a2',
          'refreshJwt': 'r2',
          'did': 'did:plc:me',
          'handle': 'me.bsky.social',
        });
      case '/xrpc/com.atproto.repo.createRecord':
        if (expireOnce && auth == 'Bearer a1') {
          expireOnce = false;
          return json({'error': 'ExpiredToken'}, 400);
        }
        return json({'uri': 'at://did:plc:me/app.bsky.feed.post/1'});
    }
    return json({}, 404);
  }

  @override
  void close({bool force = false}) {}
}

const me = BlueskyAccount(identifier: 'me.bsky.social', password: 'app-pass');

void main() {
  group('the palette', () {
    test('is the spec\'s: names, order, HEX and ink', () {
      final colours = (spec('colors.json')['colors'] as List).cast<Map>();
      expect(cheerPalette.map((c) => c.name), [
        for (final c in colours) c['name'],
      ]);
      for (final c in colours) {
        final ours = named('${c['name']}');
        expect(ours.hex, c['hex'], reason: '${c['name']}');
        expect(ours.darkInk, c['text'] == 'black', reason: '${c['name']}');
        expect(
          ours.colour.toARGB32() & 0xFFFFFF,
          int.parse('${c['hex']}'.substring(1), radix: 16),
        );
      }
    });

    test('names are read however they are written', () {
      expect(named('Old Lace').name, 'oldlace');
      expect(named('old-lace').name, 'oldlace');
      expect(named('warmwhite').name, 'oldlace');
      expect(named('warm white').name, 'oldlace');
      expect(named(' RED ').name, 'red');
      expect(named('#FDF5E6').name, 'oldlace');
      expect(named('#008000').name, 'green');
      expect(cheerColourNamed('#00ff00'), isNull, reason: 'not the feed\'s');
      expect(cheerColourNamed('teal'), isNull);
      expect(cheerColourNamed(''), isNull);
    });
  });

  group('the sentence rule', () {
    test('letters and spaces are the spec\'s', () {
      final table = spec('word-characters.json') as Map;
      List<int> flat(String k) => [
        for (final r in (table[k] as List).cast<List>()) ...r.cast<int>(),
      ];
      expect(cheerWordRanges, flat('word'));
      expect(cheerSpaceRanges, flat('space'));
    });

    for (final file in ['message-vectors.json', 'message-vectors-extra.json']) {
      test('every sentence in $file', () {
        final vectors = (spec(file)['vectors'] as List).cast<Map>();
        expect(vectors, isNotEmpty);
        final wrong = <String>[];
        for (final v in vectors) {
          final got = cheerColoursIn('${v['text']}').map((c) => c.name);
          if (got.join(',') != (v['colors'] as List).join(',')) {
            wrong.add('${jsonEncode(v['text'])} gave $got, not ${v['colors']}');
          }
        }
        expect(wrong, isEmpty, reason: wrong.take(10).join('\n'));
      });
    }
  });

  group('the history', () {
    test('is read from ThingSpeak, as it has been written over the years', () {
      final past = cheerHistoryFrom({
        'feeds': [
          {'created_at': '2014-01-01T10:00:00Z', 'field1': 'warmwhite'},
          {
            'created_at': '2017-05-01T10:00:00Z',
            'field1': 'Purple',
            'field2': '#800080',
          },
          {'created_at': '2017-05-01T10:01:00Z', 'field2': '#FF0000'},
          {'created_at': '2026-12-17T14:32:00Z', 'field1': 'teal'},
          {'created_at': 'not a time', 'field1': 'blue'},
        ],
      });
      expect(past.map((c) => c.colour.name), ['oldlace', 'purple', 'red']);
      expect(past.first.at, DateTime.utc(2014, 1, 1, 10));
    });
  });

  group('the feed', () {
    late _Source source;
    late DateTime now;
    late CheerFeed feed;

    setUp(() {
      source = _Source()
        ..past = [
          CheerChange(named('green'), DateTime(2026, 12, 17, 10)),
          CheerChange(named('purple'), DateTime(2026, 12, 17, 14, 32)),
        ];
      now = DateTime(2026, 12, 17, 15);
      feed = CheerFeed(source: source, clock: () => now);
    });

    test('nothing runs until a tile asks', () async {
      await pumpEventQueue();
      expect(source.histories + source.lives, 0);
    });

    test('the colour, since when, and the ones before', () async {
      feed.attach();
      await pumpEventQueue();
      expect(feed.colour?.name, 'purple');
      expect(feed.since, DateTime(2026, 12, 17, 14, 32));
      expect(feed.history.map((c) => c.colour.name), ['purple', 'green']);
      expect(feed.live, isTrue);

      // The broker's retained colour is the current one, not a change.
      source.broker!.add((named('purple'), true));
      await pumpEventQueue();
      expect(feed.history, hasLength(2));

      now = DateTime(2026, 12, 17, 15, 5);
      source.broker!.add((named('orange'), false));
      await pumpEventQueue();
      expect(feed.colour?.name, 'orange');
      expect(feed.since, now);
      expect(feed.history.first.colour.name, 'orange');
    });

    test('the last tile gone, the broker is let go', () async {
      feed.attach();
      feed.attach();
      await pumpEventQueue();
      feed.detach();
      expect(source.closes, 0, reason: 'one tile still watches');
      feed.detach();
      expect(source.closes, 1);
      // Seen again soon after: the history is kept, the broker asked again.
      feed.attach();
      await pumpEventQueue();
      expect(source.histories, 1);
      expect(source.lives, 2);
      feed.detach();
    });

    test('kept to the last twelve', () async {
      feed.attach();
      await pumpEventQueue();
      for (var i = 0; i < 20; i++) {
        source.broker!.add((cheerPalette[i % 11], false));
        await pumpEventQueue();
      }
      expect(feed.history, hasLength(CheerFeed.keep));
      feed.detach();
    });

    testWidgets('without the broker, ThingSpeak, and the broker tried again '
        'after a wait', (tester) async {
      source.reachable = false;
      feed.attach();
      await tester.pump();
      expect(feed.unreachable, isTrue);
      expect(feed.live, isFalse);

      source.reachable = true;
      source.past = [CheerChange(named('cyan'), DateTime(2026, 12, 17, 15))];
      // Not at once: after the first wait.
      await tester.pump(const Duration(seconds: 1));
      expect(source.lives, 1);
      await tester.pump(CheerFeed.backoff.first);
      expect(source.lives, 2);
      expect(feed.live, isTrue);
      source.broker!.add((named('cyan'), true));
      await tester.pump();
      expect(feed.colour?.name, 'cyan');
      expect(feed.unreachable, isFalse);
      feed.detach();
      await tester.pump(const Duration(minutes: 10));
    });
  });

  group('sending', () {
    late _Bluesky bluesky;
    late DateTime now;
    late CheerSender sender;

    setUp(() {
      bluesky = _Bluesky();
      now = DateTime.utc(2026, 12, 17, 15);
      sender = CheerSender(
        dio: Dio()..httpClientAdapter = bluesky,
        clock: () => now,
      );
    });

    test('posts "#cheerlights purple", its hashtag a tag, from the account '
        'on its own server', () async {
      expect(await sender.send(me, [named('purple')]), CheerSent.sent);
      expect(bluesky.asked.first.url, contains('bsky.social'));
      expect(bluesky.asked.first.body, {
        'identifier': 'me.bsky.social',
        'password': 'app-pass',
      });
      final post = bluesky.asked.last;
      expect(post.url, startsWith('https://pds.example.com/xrpc/'));
      expect(post.auth, 'Bearer a1');
      expect(post.body!['repo'], 'did:plc:me');
      final record = post.body!['record'] as Map;
      expect(record['text'], '#cheerlights purple');
      expect(record['createdAt'], '2026-12-17T15:00:00.000Z');
      final facet = (record['facets'] as List).single as Map;
      expect(facet['index'], {'byteStart': 0, 'byteEnd': 12});
      expect((facet['features'] as List).single, {
        r'$type': 'app.bsky.richtext.facet#tag',
        'tag': 'cheerlights',
      });
    });

    test('several colours play one after another', () {
      expect(
        cheerPostText([named('red'), named('green'), named('blue')]),
        '#cheerlights red then green then blue',
      );
    });

    test('one colour every 30 seconds, as CheerLights takes them', () async {
      await sender.send(me, [named('red')]);
      now = now.add(const Duration(seconds: 10));
      expect(sender.wait(me), const Duration(seconds: 20));
      expect(await sender.send(me, [named('blue')]), CheerSent.tooSoon);
      expect(bluesky.posts, hasLength(1));

      now = now.add(const Duration(seconds: 21));
      expect(sender.wait(me), isNull);
      expect(await sender.send(me, [named('blue')]), CheerSent.sent);
      expect(bluesky.posts, hasLength(2));
      expect(
        bluesky.asked.where((r) => r.url.endsWith('createSession')),
        hasLength(1),
        reason: 'signed in once, the session kept',
      );
    });

    test('an expired session is renewed, and the post made', () async {
      bluesky.expireOnce = true;
      expect(await sender.send(me, [named('pink')]), CheerSent.sent);
      expect(bluesky.asked.map((r) => r.url.split('/').last), [
        'com.atproto.server.createSession',
        'com.atproto.repo.createRecord',
        'com.atproto.server.refreshSession',
        'com.atproto.repo.createRecord',
      ]);
      expect(bluesky.asked.last.auth, 'Bearer a2');
    });

    test('a password turned away is not tried again for a while', () async {
      bluesky.signIn = 401;
      expect(await sender.send(me, [named('red')]), CheerSent.refused);
      expect(sender.wait(me), isNull, reason: 'nothing was sent');
      expect(await sender.send(me, [named('red')]), CheerSent.refused);
      expect(bluesky.asked, hasLength(1));

      // A new password is tried at once.
      bluesky.signIn = 200;
      const fixed = BlueskyAccount(
        identifier: 'me.bsky.social',
        password: 'new',
      );
      expect(await sender.send(fixed, [named('red')]), CheerSent.sent);
    });
  });

  group('voice', () {
    late _Bluesky bluesky;
    late DateTime now;
    late CheerSender sender;
    late _Source source;
    late CheerFeed feed;
    BlueskyAccount? account;

    setUp(() {
      bluesky = _Bluesky();
      now = DateTime.utc(2026, 12, 17, 15);
      sender = CheerSender(
        dio: Dio()..httpClientAdapter = bluesky,
        clock: () => now,
      );
      source = _Source()
        ..past = [CheerChange(named('blue'), DateTime(2026, 12, 17, 14))];
      feed = CheerFeed(source: source, clock: () => now);
      account = me;
    });

    CheerVoice voice() => CheerVoice(
      account: () => account,
      sender: sender,
      feed: feed,
      clock: () => now,
    );

    test('not about CheerLights, it lets it go on', () {
      expect(voice().hear('turn the lights purple'), isNull);
      expect(voice().hear('play some music'), isNull);
    });

    test('"make cheer lights purple" sends purple, once', () async {
      final v = voice();
      expect(v.hear('make cheer lights purple'), contains('purple'));
      // The other recogniser's version of the same words.
      expect(v.hear('make cheerlights purple'), contains('purple'));
      await pumpEventQueue();
      expect(bluesky.posts.map((p) => (p['record'] as Map)['text']), [
        '#cheerlights purple',
      ]);
    });

    test('too soon after the last, it says how long to wait', () async {
      final v = voice();
      v.hear('cheerlights red');
      await pumpEventQueue();
      now = now.add(const Duration(seconds: 12));
      expect(v.hear('cheerlights green'), contains('18\u00a0s'));
      expect(bluesky.posts, hasLength(1));
    });

    test('no account, no colour: it says what to do', () {
      account = null;
      expect(voice().hear('cheerlights pink'), contains('Bluesky handle'));
      account = me;
      expect(voice().hear('cheerlights'), contains('Say a colour'));
    });

    test('asked the colour while a tile is watching, it says it', () async {
      feed.attach();
      await pumpEventQueue();
      expect(
        voice().hear('what colour is cheerlights'),
        'CheerLights is blue.',
      );
      feed.detach();
    });

    test('the account is the first CheerLights tile\'s that has one', () {
      final config = ConfigService();
      DashboardWidgetConfig tile(String type, Map<String, dynamic> o) =>
          DashboardWidgetConfig(
            id: '$type${o.length}',
            type: type,
            x: 0,
            y: 0,
            width: 3,
            height: 2,
            options: o,
          );
      config.config.dashboard.widgets
        ..clear()
        ..addAll([
          tile('bluesky', {'handle': 'other', 'appPassword': 'x'}),
          tile('cheerlights', {}),
          tile('cheerlights', {
            'handle': '@me.bsky.social',
            'appPassword': ' app-pass ',
          }),
        ]);
      final found = cheerAccountOnPanel(config)!;
      expect(found.identifier, 'me.bsky.social');
      expect(found.password, 'app-pass');
      expect(cheerAccountOnPanel(null), isNull);
    });
  });

  group('the tile', () {
    late _Source source;
    late CheerFeed feed;
    late _Bluesky bluesky;
    late CheerSender sender;

    setUp(() {
      source = _Source()
        ..past = [
          CheerChange(named('green'), DateTime(2026, 12, 17, 10)),
          CheerChange(named('purple'), DateTime(2026, 12, 17, 14, 32)),
        ];
      feed = CheerFeed(source: source);
      bluesky = _Bluesky();
      sender = CheerSender(dio: Dio()..httpClientAdapter = bluesky);
    });

    // A 3×2 tile's room inside its padding, unless said.
    Widget tile(
      Map<String, dynamic> options, {
      bool shown = true,
      Size size = const Size(436, 256),
    }) => MaterialApp(
      home: Scaffold(
        body: TickerMode(
          enabled: shown,
          child: Center(
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: CheerTile(
                w: DashboardWidgetContext(
                  config: DashboardWidgetConfig(
                    id: 'w',
                    type: 'cheerlights',
                    x: 0,
                    y: 0,
                    width: 3,
                    height: 2,
                    options: options,
                  ),
                  theme: kBuiltInThemes.first,
                ),
                feed: feed,
                sender: sender,
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('shows the colour, and since when', (tester) async {
      await tester.pumpWidget(tile({}));
      await tester.pump();
      expect(find.text('Purple'), findsOneWidget);
      expect(find.text('Since 14:32'), findsOneWidget);
      expect(find.text('CheerLights'), findsOneWidget);
    });

    testWidgets('lets go of the feed while it cannot be seen', (tester) async {
      await tester.pumpWidget(tile({}));
      await tester.pump();
      expect(source.lives, 1);
      await tester.pumpWidget(tile({}, shown: false));
      expect(source.closes, 1);
      await tester.pumpWidget(tile({}, shown: true));
      await tester.pump();
      expect(source.lives, 2);
    });

    testWidgets('without an account it says how to give it one, and sends '
        'nothing', (tester) async {
      await tester.pumpWidget(tile({}));
      await tester.pump();
      await tester.tap(find.text('Purple'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('give this tile your Bluesky'),
        findsOneWidget,
      );
      await tester.tap(find.text('Orange'));
      await tester.pump();
      expect(bluesky.asked, isEmpty);
    });

    testWidgets('a colour touched is sent, and the next must wait', (
      tester,
    ) async {
      await tester.pumpWidget(
        tile({'handle': 'me.bsky.social', 'appPassword': 'app-pass'}),
      );
      await tester.pump();
      await tester.tap(find.text('Purple'));
      await tester.pumpAndSettle();
      expect(find.textContaining('@me.bsky.social'), findsOneWidget);
      expect(find.text('Old lace'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.text('Orange'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(
        bluesky.posts.single['record'],
        containsPair('text', '#cheerlights orange'),
      );
      expect(find.textContaining('Sent orange'), findsOneWidget);

      await tester.tap(find.text('Pink'));
      await tester.pump();
      expect(bluesky.posts, hasLength(1), reason: 'within the half minute');

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 31));
    });

    const account = {'handle': 'me.bsky.social', 'appPassword': 'app-pass'};
    // 4×3 on the panel, inside its padding.
    const big = Size(595, 404);

    test('the colours go on the tile only where each fits a finger', () {
      // Inside the padding: 3×2, 4×2, 2×3 and 2×2 are too small for them.
      for (final small in const [
        Size(436, 256),
        Size(595, 256),
        Size(276, 404),
        Size(276, 256),
      ]) {
        expect(CheerTile.gridFor(small), isNull, reason: '$small');
      }
      // 3×3, 4×3 and 6×2 have room.
      for (final roomy in const [Size(436, 404), big, Size(913, 256)]) {
        final grid = CheerTile.gridFor(roomy);
        expect(grid, isNotNull, reason: '$roomy');
        expect(grid!.disc, greaterThanOrEqualTo(52));
        expect(grid.cell * grid.columns, lessThanOrEqualTo(roomy.width));
      }
    });

    testWidgets('on a big tile, a colour touched is sent at once', (
      tester,
    ) async {
      await tester.pumpWidget(tile(account, size: big));
      await tester.pump();
      expect(find.text('Old lace'), findsOneWidget, reason: 'on the tile');
      expect(find.textContaining('@me.bsky.social'), findsOneWidget);
      for (final name in ['Purple', 'Orange', 'Pink']) {
        final swatch = find.ancestor(
          of: find.text(name),
          matching: find.byType(InkWell),
        );
        final disc = tester.getRect(
          find.descendant(of: swatch, matching: find.byType(Container)).first,
        );
        expect(disc.width, greaterThanOrEqualTo(52), reason: name);
      }

      await tester.runAsync(() async {
        await tester.tap(find.text('Orange'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        bluesky.posts.single['record'],
        containsPair('text', '#cheerlights orange'),
      );
      expect(find.textContaining('Sent orange'), findsOneWidget);

      await tester.tap(find.text('Pink'));
      await tester.pump();
      expect(bluesky.posts, hasLength(1), reason: 'within the half minute');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 31));
    });

    testWidgets('a big tile with no account to send from opens the window', (
      tester,
    ) async {
      await tester.pumpWidget(tile({}, size: big));
      await tester.pump();
      expect(find.text('Orange'), findsNothing);
      await tester.tap(find.text('Purple'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        find.textContaining('give this tile your Bluesky'),
        findsOneWidget,
      );
    });

    testWidgets('a colour sent by voice makes a big tile wait too', (
      tester,
    ) async {
      await tester.pumpWidget(tile(account, size: big));
      await tester.pump();
      final voice = CheerVoice(
        account: () => cheerAccountOf(account),
        sender: sender,
        feed: feed,
      );
      await tester.runAsync(() async {
        voice.hear('make cheerlights blue');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.textContaining('Try again in'), findsOneWidget);
      await tester.tap(find.text('Orange'));
      await tester.pump();
      expect(bluesky.posts, hasLength(1));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 31));
    });

    testWidgets('says so when CheerLights cannot be reached', (tester) async {
      source.reachable = false;
      await tester.pumpWidget(tile({}));
      await tester.pump();
      expect(find.textContaining('cannot be reached'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 10));
    });
  });

  test('declares what it brings', () {
    expect(widgetTypes.single.type, 'cheerlights');
    expect(widgetTypes.single.options.map((o) => o.key), [
      'handle',
      'appPassword',
    ]);
    expect(
      widgetTypes.single.options.last.kind,
      OptionKind.secret,
      reason: 'the app password is never shown back',
    );
  });
}
