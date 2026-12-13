import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:home_canvas/dashboard/dashboard_model.dart';
import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/immich_library/immich_library_widget.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/updates/updates_widget.dart';
import 'package:home_canvas/dashboard/widgets/widgets.dart';
import 'package:home_canvas/models/immich_models.dart';
import 'package:home_canvas/screens/setup_screen.dart';
import 'package:home_canvas/services/config_service.dart';
import 'package:home_canvas/services/immich_service.dart';

import '../tile_shapes.dart';

/// Immich is optional: a panel may have none. Its tiles say so, calmly,
/// and ask it nothing — no request, no retry — until one is connected, and
/// then load without a restart.

/// A config that is never written to disk, connected and disconnected by
/// hand. The address is made up.
class _Config extends ConfigService {
  @override
  Future<void> save() async {}

  void connect() {
    config
      ..immichUrl = 'https://photos.example'
      ..apiKey = 'made-up-key';
    notifyListeners();
  }
}

/// Immich, counted: every question asked of it is written down.
class _Immich extends ImmichService {
  _Immich(super.config);

  final asked = <String>[];

  /// Unreachable: every question fails, as at boot before the network.
  bool down = false;

  Future<T> _answer<T>(String what, T answer) async {
    asked.add(what);
    if (down) throw StateError('Immich is unreachable');
    return answer;
  }

  @override
  Future<List<Asset>> getRandomAssets({int count = 12}) => _answer('random', [
    const Asset(id: 'a', type: AssetType.image),
    const Asset(id: 'b', type: AssetType.image),
  ]);

  @override
  Future<List<Asset>> getAlbumAssets(
    String albumId, {
    bool forceRefresh = false,
  }) => _answer('album', const <Asset>[]);

  @override
  Future<List<({Asset asset, int year})>> getMemories(DateTime day) =>
      _answer('memories', [
        (
          asset: const Asset(id: 'm', type: AssetType.image),
          year: DateTime.now().year - 3,
        ),
      ]);

  @override
  Future<String?> placeOf(String assetId) => _answer('place', null);

  @override
  Future<LibraryStats> libraryStats({int recentDays = 30}) => _answer(
    'stats',
    const LibraryStats(
      photos: 5429,
      videos: 301,
      addedRecently: 12,
      recentDays: 30,
    ),
  );

  @override
  Future<List<Person>> people() => _answer('people', [
    Person(id: '1', name: 'Sam', birthDate: DateTime(2001, 12, 1)),
  ]);

  @override
  Future<String> serverVersion() => _answer('version', '3.2.2');

  @override
  Future<List<Album>?> getCachedAlbums({
    Duration maxAge = const Duration(days: 7),
  }) => _answer('cached albums', null);

  @override
  Future<List<Album>> getAlbums({bool forceRefresh = false}) =>
      _answer('albums', const [
        Album(id: 'x', name: 'Summer', assetCount: 3, thumbnailAssetId: 'c'),
      ]);

  @override
  Future<void> warmAlbumCovers(List<Album> albums) async {}
}

const notConnected = 'Not connected to Immich';
const connect = 'Connect to Immich';

void main() {
  setUpAll(registerBuiltInWidgets);

  late _Config config;
  late _Immich immich;

  setUp(() {
    config = _Config();
    immich = _Immich(config);
  });
  tearDown(() {
    ImmichLibraryWidget.last = null;
    UpdatesWidget.debugLatestImmich = null;
    UpdatesWidget.debugRunningImmich = null;
  });

  Future<void> draw(
    WidgetTester tester,
    String type,
    (int, int) shape, {
    Map<String, dynamic>? options,
  }) async {
    tester.view.physicalSize = const Size(1920, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final t = WidgetRegistry.find(type)!;
    final w = DashboardWidgetContext(
      theme: kBuiltInThemes.first,
      config: DashboardWidgetConfig(
        id: 'w',
        type: type,
        x: 0,
        y: 0,
        width: shape.$1,
        height: shape.$2,
        options: options,
      ),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ConfigService>.value(value: config),
          Provider<ImmichService>.value(value: immich),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox.fromSize(
                size: tile(shape.$1, shape.$2),
                child: Builder(builder: (context) => t.build(context, w)),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// At every size it can be: the words, no overflow, a button only where
  /// there is room for one — and, hours later, still nothing asked.
  Future<void> calmWithout(
    WidgetTester tester,
    String type, {
    required bool buttonAtSmallest,
    Map<String, dynamic>? options,
  }) async {
    final t = WidgetRegistry.find(type)!;
    final smallest = (t.minWidth, t.minHeight);
    for (final (w, h) in shapes) {
      if (w < t.minWidth || h < t.minHeight) continue;
      await draw(tester, type, (w, h), options: options);
      expect(tester.takeException(), isNull, reason: '$type at $w × $h');
      expect(find.text(notConnected), findsOneWidget, reason: '$w × $h');
    }
    await draw(tester, type, smallest, options: options);
    expect(
      find.text(connect),
      buttonAtSmallest ? findsOneWidget : findsNothing,
      reason: 'at its smallest, ${smallest.$1} × ${smallest.$2}',
    );
    await draw(tester, type, (4, 3), options: options);
    expect(find.text(connect), findsOneWidget, reason: 'at 4 × 3');
    // Long enough for any retry or refresh to have come round.
    await tester.pump(const Duration(hours: 2));
    expect(immich.asked, isEmpty);
    await tester.pumpWidget(const SizedBox());
  }

  /// Connected while it is on screen, as from Settings: it loads, and
  /// shows what it was given.
  Future<void> loadsOnceConnected(
    WidgetTester tester,
    String type,
    String question, {
    String? shows,
    Map<String, dynamic>? options,
  }) async {
    await draw(tester, type, (4, 3), options: options);
    expect(find.text(notConnected), findsOneWidget);
    config.connect();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(immich.asked, contains(question));
    expect(find.text(notConnected), findsNothing);
    if (shows != null) expect(find.text(shows), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  }

  group('Photo', () {
    testWidgets(
      'without Immich, says so and asks nothing',
      (t) => calmWithout(t, 'immich', buttonAtSmallest: false),
    );
    testWidgets(
      'loads once Immich is connected',
      (t) => loadsOnceConnected(t, 'immich', 'random'),
    );
    testWidgets('connected but unreachable, still says it is waiting', (
      tester,
    ) async {
      config.connect();
      immich.down = true;
      await draw(tester, 'immich', (4, 3));
      await tester.pump();
      expect(find.text('Waiting for Immich…'), findsOneWidget);
      expect(find.text(notConnected), findsNothing);
      // And keeps trying.
      await tester.pump(const Duration(seconds: 5));
      expect(immich.asked.length, greaterThan(1));
      await tester.pumpWidget(const SizedBox());
    });
    testWidgets('its button opens the Immich connection', (tester) async {
      await draw(tester, 'immich', (4, 3));
      await tester.tap(find.text(connect));
      await tester.pumpAndSettle();
      expect(find.byType(SetupScreen), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('On this day', () {
    testWidgets(
      'without Immich, says so and asks nothing',
      (t) => calmWithout(t, 'memories', buttonAtSmallest: true),
    );
    testWidgets(
      'loads once Immich is connected',
      (t) =>
          loadsOnceConnected(t, 'memories', 'memories', shows: '3 years ago'),
    );
    testWidgets('connected but unreachable, still says it is waiting', (
      tester,
    ) async {
      config.connect();
      immich.down = true;
      await draw(tester, 'memories', (4, 6));
      await tester.pump();
      expect(find.text('Waiting for Immich…'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('Immich library', () {
    testWidgets(
      'without Immich, says so and asks nothing',
      (t) => calmWithout(t, 'immich_library', buttonAtSmallest: false),
    );
    testWidgets('loads once Immich is connected', (tester) async {
      await loadsOnceConnected(
        tester,
        'immich_library',
        'stats',
        shows: '5,429',
        options: {'showLatest': false},
      );
    });
    testWidgets('shows the figures it was given once connected', (
      tester,
    ) async {
      config.connect();
      await draw(tester, 'immich_library', (4, 3));
      await tester.pump();
      expect(find.text('5,429'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('Birthdays', () {
    testWidgets(
      'without Immich, says so and asks nothing',
      (t) => calmWithout(t, 'birthdays', buttonAtSmallest: false),
    );
    testWidgets(
      'loads once Immich is connected',
      (t) => loadsOnceConnected(t, 'birthdays', 'people', shows: 'Sam'),
    );
  });

  group('Photo albums', () {
    testWidgets('loads once Immich is connected', (tester) async {
      await loadsOnceConnected(
        tester,
        'immich_albums',
        'albums',
        shows: 'Summer',
      );
    });
  });

  group('Updates', () {
    final options = {'homeAssistant': false, 'unifi': false};

    testWidgets('without Immich, asks neither it nor GitHub', (tester) async {
      // With no stand-in versions, a look at Immich would begin by asking
      // the server its version, then GitHub: neither is asked.
      await draw(tester, 'updates', (4, 3), options: options);
      await tester.pump(const Duration(hours: 1));
      expect(immich.asked, isEmpty);
      expect(find.text('Everything is up to date'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('without Immich, has no Immich row', (tester) async {
      UpdatesWidget.debugLatestImmich = 'v3.3.0';
      UpdatesWidget.debugRunningImmich = '3.2.2';
      await draw(tester, 'updates', (4, 3), options: options);
      await tester.pump();
      expect(find.text('Immich server'), findsNothing);
      expect(find.text('Everything is up to date'), findsOneWidget);
      // Connected later: looked at then.
      config.connect();
      await tester.pump();
      await tester.pump();
      expect(find.text('Immich server'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
