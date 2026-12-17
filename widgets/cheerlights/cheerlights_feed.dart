import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import 'cheerlights_colours.dart';

/// A colour CheerLights went to, and when.
@immutable
class CheerChange {
  const CheerChange(this.colour, this.at);
  final CheerColour colour;
  final DateTime at;
}

/// Where the colour is read from, swapped for a stand-in by the tests.
abstract class CheerSource {
  /// The last [count] changes, oldest first, from ThingSpeak channel 1417.
  Future<List<CheerChange>> history(int count);

  /// Each colour as the broker sends it — the current one first, as soon as
  /// it is subscribed to — with whether it is that retained one. Ends when
  /// the connection does; null when it could not be made.
  Future<Stream<(CheerColour, bool)>?> live();

  /// Lets go of [live]'s connection.
  void close();
}

/// The CheerLights colour now, the last few before it, and when it changed:
/// one for every tile on the panel, running only while one is on screen.
///
/// Live over MQTT, which the broker pushes within a second or two, with the
/// current colour retained so it arrives as soon as it is subscribed to.
/// ThingSpeak gives what came before, and the colour itself if the broker
/// cannot be reached — read no more than every half minute, well above its
/// fifteen-second floor.
class CheerFeed extends ChangeNotifier {
  CheerFeed({CheerSource? source, DateTime Function()? clock})
    : _source = source ?? _NetworkSource(),
      _clock = clock ?? DateTime.now;

  /// The one the tiles share.
  static final CheerFeed shared = CheerFeed();

  final CheerSource _source;
  final DateTime Function() _clock;

  /// How many past colours are kept, the newest first.
  static const keep = 12;

  /// The waits between attempts to reach the broker, so an outage is not met
  /// by a storm of reconnections; the last one repeats.
  static const backoff = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 60),
    Duration(minutes: 5),
  ];

  /// How often ThingSpeak is read while the broker cannot be.
  static const poll = Duration(seconds: 30);

  int _viewers = 0;
  int _generation = 0;
  int _failures = 0;
  StreamSubscription<(CheerColour, bool)>? _live;
  Timer? _retry;
  Timer? _polling;
  DateTime? _historyAt;

  /// The colour now; null until it has been heard.
  CheerColour? get colour => _colour;
  CheerColour? _colour;

  /// The changes heard of, the newest first: at most [keep].
  List<CheerChange> get history => List.unmodifiable(_history);
  final List<CheerChange> _history = [];

  /// When it went to [colour], if known.
  DateTime? get since {
    final last = _history.isEmpty ? null : _history.first;
    return last != null && last.colour == _colour ? last.at : null;
  }

  /// Whether the broker is connected, for changes the moment they happen.
  bool get live => _live != null;

  /// Whether neither the broker nor ThingSpeak could be reached, and so
  /// there is no colour to show.
  bool get unreachable => _unreachable;
  bool _unreachable = false;

  /// Ask for the colour. Balanced by [detach].
  void attach() {
    _viewers++;
    if (_viewers == 1) _start();
  }

  /// Stop asking. The connection closes when the last tile goes.
  void detach() {
    if (_viewers == 0) return;
    _viewers--;
    if (_viewers == 0) _stop();
  }

  void _start() {
    final generation = ++_generation;
    // History is kept between viewings; fetched again only when stale.
    final at = _historyAt;
    if (at == null || _clock().difference(at) > const Duration(minutes: 2)) {
      unawaited(_readHistory(generation));
    }
    unawaited(_connect(generation));
  }

  void _stop() {
    _generation++;
    _retry?.cancel();
    _retry = null;
    _polling?.cancel();
    _polling = null;
    unawaited(_live?.cancel());
    _live = null;
    _source.close();
  }

  Future<void> _readHistory(int generation) async {
    try {
      final past = await _source.history(keep);
      if (generation != _generation) return;
      _historyAt = _clock();
      _history
        ..clear()
        ..addAll(past.reversed.take(keep));
      // While the broker is connected its colour wins over a history read
      // a moment before; without it, ThingSpeak's newest is the colour.
      if (_history.isNotEmpty && (_live == null || _colour == null)) {
        _colour = _history.first.colour;
      }
      _unreachable = false;
      notifyListeners();
    } catch (_) {
      if (generation != _generation) return;
      _unreachable = _colour == null;
      notifyListeners();
    }
  }

  Future<void> _connect(int generation) async {
    Stream<(CheerColour, bool)>? stream;
    try {
      stream = await _source.live();
    } catch (_) {
      stream = null;
    }
    if (generation != _generation) {
      if (stream != null) _source.close();
      return;
    }
    if (stream == null) {
      _lost(generation);
      return;
    }
    _failures = 0;
    _polling?.cancel();
    _polling = null;
    _live = stream.listen(
      (heard) => _heard(heard.$1, retained: heard.$2),
      onDone: () => _lost(generation),
      onError: (_) {},
      cancelOnError: false,
    );
    notifyListeners();
  }

  /// The broker could not be reached, or let go: ThingSpeak until it can.
  void _lost(int generation) {
    if (generation != _generation) return;
    unawaited(_live?.cancel());
    _live = null;
    _source.close();
    _polling ??= Timer.periodic(poll, (_) => _readHistory(_generation));
    final wait = backoff[min(_failures, backoff.length - 1)];
    _failures++;
    _retry?.cancel();
    _retry = Timer(wait, () {
      _retry = null;
      if (generation == _generation) unawaited(_connect(generation));
    });
    notifyListeners();
  }

  void _heard(CheerColour colour, {required bool retained}) {
    // The retained colour is the one already showing, not a change now.
    if (!retained) {
      _history.insert(0, CheerChange(colour, _clock()));
      if (_history.length > keep) _history.removeRange(keep, _history.length);
    }
    _colour = colour;
    _unreachable = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _viewers = 0;
    _stop();
    super.dispose();
  }
}

/// ThingSpeak and the CheerLights broker, for real.
class _NetworkSource implements CheerSource {
  final _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 10),
      headers: const {'User-Agent': 'HomeCanvas'},
    ),
  );
  MqttServerClient? _client;

  @override
  Future<List<CheerChange>> history(int count) async {
    final r = await _dio.get<Map<String, dynamic>>(
      'https://api.thingspeak.com/channels/1417/feeds.json',
      queryParameters: {'results': count},
    );
    return cheerHistoryFrom(r.data);
  }

  @override
  Future<Stream<(CheerColour, bool)>?> live() async {
    close();
    final id = 'homecanvas-${Random().nextInt(1 << 32).toRadixString(16)}';
    // One attempt, and its own timeouts: the panel reconnects by itself,
    // after a wait, rather than the library retrying every five seconds.
    // Never socketTimeout, which cuts the wait for the broker's answer to
    // ten milliseconds (see the app's VIDAA client).
    final c =
        MqttServerClient.withPort(
            'mqtt.cheerlights.com',
            id,
            1883,
            maxConnectionAttempts: 1,
          )
          ..connectionTimeout = 8000
          ..connectTimeoutPeriod = 8000
          ..keepAlivePeriod = 60
          ..disconnectOnNoResponsePeriod = 30
          ..autoReconnect = false
          ..logging(on: false);
    c.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(id)
        .startClean();
    final out = StreamController<(CheerColour, bool)>();
    c.onDisconnected = () => unawaited(out.close());
    try {
      await c.connect().timeout(const Duration(seconds: 20));
    } catch (_) {
      c.disconnect();
      return null;
    }
    if (c.connectionStatus?.state != MqttConnectionState.connected) {
      c.disconnect();
      return null;
    }
    _client = c;
    c.updates?.listen((events) {
      for (final e in events) {
        final message = e.payload;
        if (message is! MqttPublishMessage) continue;
        final colour = cheerColourNamed(
          MqttPublishPayload.bytesToStringAsString(message.payload.message),
        );
        // Anything not in the palette changes nothing.
        if (colour != null && !out.isClosed) {
          out.add((colour, message.header?.retain ?? false));
        }
      }
    });
    c.subscribe('color', MqttQos.atMostOnce);
    return out.stream;
  }

  @override
  void close() {
    _client?.disconnect();
    _client = null;
  }
}

/// ThingSpeak's feed as changes, oldest first. Entries with no colour in the
/// palette are left out; times are UTC, and kept so.
@visibleForTesting
List<CheerChange> cheerHistoryFrom(Map<String, dynamic>? json) {
  final out = <CheerChange>[];
  for (final f in (json?['feeds'] as List? ?? const []).whereType<Map>()) {
    final colour =
        cheerColourNamed('${f['field1'] ?? ''}') ??
        cheerColourNamed('${f['field2'] ?? ''}'.toLowerCase());
    final at = DateTime.tryParse('${f['created_at'] ?? ''}');
    if (colour != null && at != null) out.add(CheerChange(colour, at));
  }
  return out;
}
