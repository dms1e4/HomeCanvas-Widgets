import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:home_canvas/dashboard/dashboard_model.dart';
import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/dms1e4_pc_stats/dms1e4_pc_stats.dart';
import 'package:home_canvas/dashboard/widgets/custom/addons/dms1e4_pc_stats/pc_stats_api.dart';
import 'package:home_canvas/l10n/l10n.dart';

const String _statsBody = '''
{
  "schema": 1,
  "host": "SIMONE",
  "time": "2026-12-18T17:21:22Z",
  "cpu": { "name": "Intel Core i5-11400F", "usage": 12.4, "temp": 54.0 },
  "gpu": { "name": "AMD Radeon RX 7600", "usage": 33.0, "temp": 61.0, "tempKind": "core" },
  "issues": []
}
''';

const String _missingCpuTempBody = '''
{
  "schema": 1,
  "host": "SIMONE",
  "time": "2026-12-18T17:21:22Z",
  "cpu": { "name": "Intel Core i5-11400F", "usage": 3.2, "temp": null },
  "gpu": { "name": "AMD Radeon RX 7600", "usage": 1.0, "temp": 35.0, "tempKind": "core" },
  "issues": ["cpu_temp_unavailable"]
}
''';

const String _allNullBody = '''
{
  "schema": 1,
  "host": "SIMONE",
  "time": "2026-12-18T17:21:22Z",
  "cpu": { "name": null, "usage": null, "temp": null },
  "gpu": { "name": null, "usage": null, "temp": null, "tempKind": null },
  "issues": ["cpu_usage_unavailable", "cpu_temp_unavailable", "gpu_usage_unavailable", "gpu_temp_unavailable"]
}
''';

const String _longNamesStatsBody = '''
{
  "schema": 1,
  "host": "DESKTOP-STUDIO-PRINCIPALE",
  "time": "2026-12-18T17:21:22Z",
  "cpu": { "name": "12th Gen Intel(R) Core(TM) i9-12900K Very Long Processor Name", "usage": 12.4, "temp": 54.0 },
  "gpu": { "name": "NVIDIA GeForce RTX 4090 Founders Edition Long Name", "usage": 33.0, "temp": 61.0, "tempKind": "core" },
  "issues": []
}
''';

/// Test-only valid SHA-256 fingerprint (64 lowercase hex characters).
const String _fakeFingerprint =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

/// Second test-only valid SHA-256 fingerprint, different from the first.
const String _fakeFingerprint2 =
    'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210';

PcStatsSnapshot _snapshot({String host = 'SIMONE', double cpuUsage = 12.4}) =>
    PcStatsSnapshot.parse(
      _statsBody
          .replaceFirst('"SIMONE"', '"$host"')
          .replaceFirst('12.4', '$cpuUsage'),
    );

DashboardWidgetContext _ctx([
  Map<String, dynamic> options = const {},
  DashboardTheme? theme,
]) => DashboardWidgetContext(
  config: DashboardWidgetConfig(
    id: 'w1',
    type: pcStatsType,
    x: 0,
    y: 0,
    width: 3,
    height: 3,
    options: <String, dynamic>{'fingerprint': _fakeFingerprint, ...options},
  ),
  theme: theme ?? kBuiltInThemes.first,
);

Widget _host(
  Widget child, {
  bool shown = true,
  Size size = const Size(360, 340),
  double textScale = 1.0,
}) => MaterialApp(
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(
        body: TickerMode(
          enabled: shown,
          child: Center(
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: child,
            ),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _pumpFetch(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

Future<void> _pumpHttpFetch(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(
    this.body, {
    this.status = 200,
    this.bodyForPath,
    this.statusForPath,
  });

  final String body;
  final int status;
  final String Function(String path)? bodyForPath;
  final int Function(String path)? statusForPath;
  final List<RequestOptions> requests = [];
  int closeCalls = 0;
  bool closed = false;
  bool closedWithForce = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final path = options.uri.path;
    return ResponseBody.fromString(
      bodyForPath?.call(path) ?? body,
      statusForPath?.call(path) ?? status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {
    closeCalls++;
    closed = true;
    closedWithForce = force;
  }
}

void main() {
  group('descriptor', () {
    test('declares the PC stats widget type and options from the plan', () {
      final t = pcStatsWidgetType;

      expect(t.type, 'dms1e4_pc_stats');
      expect(t.name, 'PC stats');
      expect(t.category, WidgetCategory.homeLab);
      expect(t.glyph, '🖥️');
      expect(t.defaultWidth, 3);
      expect(t.defaultHeight, 3);
      expect(t.minWidth, 2);
      expect(t.minHeight, 2);
      expect(t.fitsItself, isTrue);
      expect(widgetTypes, [pcStatsWidgetType]);

      final options = {for (final o in t.options) o.key: o};
      expect(options.keys, [
        'address',
        'name',
        'refresh',
        'token',
        'fingerprint',
      ]);

      expect(options['address']!.kind, OptionKind.text);
      expect(options['address']!.defaultValue, '');
      expect(options['address']!.help, contains('https://192.168.1.213:8765'));
      expect(
        options['address']!.help,
        contains('https://github.com/dms1e4/PFMonitor'),
      );
      expect(options['address']!.help, contains('Windows service'));
      expect(options['address']!.help, contains('firewall rule'));
      expect(options['address']!.help, contains('PawnIO'));
      expect(options['address']!.help, contains('n/a'));
      expect(options['name']!.kind, OptionKind.text);
      expect(options['name']!.help, contains('Optional'));
      expect(options['refresh']!.kind, OptionKind.choice);
      expect(options['refresh']!.defaultValue, '2');
      expect(options['refresh']!.choices.keys, ['2', '3', '5', '10']);
      expect(options['refresh']!.help, contains('visible'));
      expect(options['refresh']!.help, contains('2 s'));
      expect(options['token']!.kind, OptionKind.secret);
      expect(options['token']!.defaultValue, '');
      expect(options['token']!.help, contains('Optional'));
      expect(
        options['token']!.help,
        contains('https://github.com/dms1e4/PFMonitor'),
      );
      expect(options['token']!.help, contains('--rotate-token'));
      expect(options['token']!.help, contains('unencrypted'));
      expect(options['fingerprint']!.kind, OptionKind.text);
      expect(
        options['fingerprint']!.label,
        'Certificate fingerprint (SHA-256)',
      );
      expect(options['fingerprint']!.defaultValue, '');
      expect(
        options['fingerprint']!.help,
        contains('https://github.com/dms1e4/PFMonitor'),
      );
      expect(options['fingerprint']!.help, contains('SHA-256'));
      expect(options['fingerprint']!.help, contains('Windows service'));
      expect(options['fingerprint']!.help, contains('PawnIO'));

      expect(t.preview, isNotEmpty);
      final previewTexts = t.preview.map((line) => line.text).toList();
      expect(previewTexts, [
        'PC stats',
        'CPU  12%  ·  54 °C',
        'GPU  33%  ·  61 °C',
        'Updated now',
      ]);
      for (final line in t.preview.where(
        (line) => line.text.startsWith('CPU ') || line.text.startsWith('GPU '),
      )) {
        expect(line.text, contains('°C'));
        expect(line.text, contains('·'));
        expect(line.scale, lessThanOrEqualTo(0.10));
      }
      expect(t.description, contains('https://github.com/dms1e4/PFMonitor'));
      expect(t.description, contains('HomeCanvasPcStats'));
      expect(t.description, contains('firewall rule'));
      expect(t.description, contains('PawnIO'));
      expect(t.description, contains('n/a'));
      expect(t.description, contains('cpu_temp_unavailable'));
      expect(t.description, contains('2x2'));
      expect(t.description, contains('3x3'));
      expect(t.description.length, lessThanOrEqualTo(400));
      expect(options['name']!.help, contains('3x3'));
      expect(options['name']!.help, contains('2x2'));
    });
  });

  group('address parsing', () {
    test(
      'accepts HTTPS with private IPv4 and explicit port, normalizing path',
      () {
        expect(
          parsePcStatsAddress('https://192.168.1.213:8765')?.toString(),
          'https://192.168.1.213:8765',
        );
        expect(
          parsePcStatsAddress('  https://192.168.1.213:8765/  ')?.toString(),
          'https://192.168.1.213:8765',
        );
        expect(parsePcStatsAddress('https://10.0.0.5:443')?.port, 443);
        expect(
          parsePcStatsAddress('https://10.0.0.5:443')?.toString(),
          'https://10.0.0.5',
        );
        expect(
          parsePcStatsAddress('https://10.0.0.5:8443')?.toString(),
          'https://10.0.0.5:8443',
        );
        expect(
          parsePcStatsAddress('https://172.16.0.1:8765')?.toString(),
          'https://172.16.0.1:8765',
        );
        expect(
          parsePcStatsAddress('https://172.31.255.254:8765')?.toString(),
          'https://172.31.255.254:8765',
        );
        expect(
          parsePcStatsAddress('https://172.16.0.0:8765')?.toString(),
          'https://172.16.0.0:8765',
        );
        expect(
          parsePcStatsAddress('https://192.168.0.0:8765')?.toString(),
          'https://192.168.0.0:8765',
        );
        expect(
          parsePcStatsAddress('https://192.168.255.255:8765')?.toString(),
          'https://192.168.255.255:8765',
        );
      },
    );

    test(
      'rejects loopback, link-local, public, hostname and decorated addresses',
      () {
        for (final raw in <String>[
          '',
          '   ',
          '192.168.1.213:8765',
          'http://192.168.1.213:8765',
          'https://192.168.1.213',
          'https://192.168.1.213:0',
          'https://192.168.1.213:65536',
          'https://8.8.8.8:8765',
          'https://127.0.0.1:8765',
          'https://127.0.0.2:8765',
          'https://127.255.255.255:8765',
          'https://127.1:8765',
          'https://127.0.0.1/',
          'https://169.254.169.254:8765',
          'https://169.254.0.1:8765',
          'https://0x7f.0.0.1:8765',
          'https://0x7f000001:8765',
          'https://2130706433:8765',
          'https://0177.0.0.1:8765',
          'https://127.0.0.1.nip.io:8765',
          'https://192.168.1.213.nip.io:8765',
          'https://192.168.1.213:8765@evil.example',
          'https://evil.example@192.168.1.213:8765',
          'https://[::ffff:192.168.1.213]:8765',
          'https://[::ffff:127.0.0.1]:8765',
          'https://[::1]:8765',
          'https://172.15.0.1:8765',
          'https://172.32.0.1:8765',
          'https://192.169.1.1:8765',
          'https://192.168.1:8765',
          'https://192.168.1.256:8765',
          'https://192.168.01.2:8765',
          'https://example.com:8765',
          'https://localhost:8765',
          'https://user:pass@192.168.1.213:8765',
          'https://192.168.1.213:8765/path',
          'https://192.168.1.213:8765/?x=1',
          'https://192.168.1.213:8765/#frag',
        ]) {
          expect(parsePcStatsAddress(raw), isNull, reason: raw);
        }
      },
    );
  });

  group('fingerprint normalization', () {
    test('accepts upper/lower case with colons and spaces', () {
      expect(normalizePcStatsFingerprint(_fakeFingerprint), _fakeFingerprint);
      expect(
        normalizePcStatsFingerprint(_fakeFingerprint.toUpperCase()),
        _fakeFingerprint,
      );
      final colonSeparated = [
        for (var i = 0; i < 32; i++)
          _fakeFingerprint.substring(i * 2, i * 2 + 2),
      ].join(':').toUpperCase();
      expect(
        normalizePcStatsFingerprint(' $colonSeparated '),
        _fakeFingerprint,
      );
      expect(
        normalizePcStatsFingerprint(
          _fakeFingerprint.replaceAllMapped(RegExp(r'.{8}'), (m) => '${m[0]} '),
        ),
        _fakeFingerprint,
      );
    });

    test('rejects missing, short, non-hex and unsupported separators', () {
      for (final raw in <String>[
        '',
        '   ',
        'a' * 63,
        'a' * 65,
        'g' * 64,
        '${_fakeFingerprint.substring(2)}-aa',
        '${_fakeFingerprint.substring(2)}:',
        'sha256:$_fakeFingerprint',
      ]) {
        expect(normalizePcStatsFingerprint(raw), isNull, reason: raw);
      }
    });
  });

  group('fetchPcStats', () {
    test('configures HomeCanvas client timeouts, redirects, pinning and fixed path', () async {
      final base = Uri.parse('https://192.168.1.213:8765');
      final client = pcStatsHttpClient(base, _fakeFingerprint);
      addTearDown(() => client.close(force: true));
      expect(client.options.connectTimeout, const Duration(seconds: 2));
      expect(client.options.receiveTimeout, const Duration(seconds: 4));
      expect(client.options.followRedirects, isFalse);

      final adapter = _FakeAdapter(_statsBody);
      final dio = pcStatsDioWithAdapter(adapter);
      final snapshot = await fetchPcStats(
        _ctx({
          'address': 'https://192.168.1.213:8765/',
          'token': '  not-a-real-token  ',
        }),
        dio: dio,
      );

      expect(snapshot.cpu.usage, 12.4);
      expect(adapter.requests, hasLength(1));
      final req = adapter.requests.single;
      expect(req.uri.toString(), 'https://192.168.1.213:8765/v1/stats');
      expect(req.method, 'GET');
      expect(req.followRedirects, isFalse);
      expect(req.responseType, ResponseType.plain);
      expect(req.headers['Authorization'], 'Bearer not-a-real-token');
    });

    test('omits Authorization when the token option is empty', () async {
      final adapter = _FakeAdapter(_statsBody);
      final dio = pcStatsDioWithAdapter(adapter);

      await fetchPcStats(
        _ctx({'address': 'https://192.168.1.213:8765'}),
        dio: dio,
      );

      expect(
        adapter.requests.single.headers.containsKey('Authorization'),
        isFalse,
      );
    });

    test('rejects missing or invalid address and fingerprint before any network call', () async {
      final adapter = _FakeAdapter(_statsBody);
      final dio = pcStatsDioWithAdapter(adapter);

      await expectLater(
        fetchPcStats(_ctx({'fingerprint': _fakeFingerprint}), dio: dio),
        throwsA(
          isA<PcStatsConfigurationException>()
              .having(
                (e) => e.problem,
                'problem',
                PcStatsConfigurationProblem.addressMissing,
              )
              .having((e) => e.missing, 'missing', isTrue),
        ),
      );
      await expectLater(
        fetchPcStats(
          _ctx({
            'address': 'http://192.168.1.213:8765',
            'fingerprint': _fakeFingerprint,
          }),
          dio: dio,
        ),
        throwsA(
          isA<PcStatsConfigurationException>().having(
            (e) => e.problem,
            'problem',
            PcStatsConfigurationProblem.addressInvalid,
          ),
        ),
      );
      await expectLater(
        fetchPcStats(
          _ctx({
            'address': 'https://8.8.8.8:8765',
            'fingerprint': _fakeFingerprint,
          }),
          dio: dio,
        ),
        throwsA(
          isA<PcStatsConfigurationException>().having(
            (e) => e.problem,
            'problem',
            PcStatsConfigurationProblem.addressInvalid,
          ),
        ),
      );
      await expectLater(
        fetchPcStats(
          _ctx({'address': 'https://192.168.1.213:8765', 'fingerprint': ''}),
          dio: dio,
        ),
        throwsA(
          isA<PcStatsConfigurationException>()
              .having(
                (e) => e.problem,
                'problem',
                PcStatsConfigurationProblem.fingerprintMissing,
              )
              .having((e) => e.missing, 'missing', isTrue),
        ),
      );
      await expectLater(
        fetchPcStats(
          _ctx({
            'address': 'https://192.168.1.213:8765',
            'fingerprint': 'not-a-fingerprint',
          }),
          dio: dio,
        ),
        throwsA(
          isA<PcStatsConfigurationException>().having(
            (e) => e.problem,
            'problem',
            PcStatsConfigurationProblem.fingerprintInvalid,
          ),
        ),
      );
      await expectLater(
        fetchPcStatsHealth(
          _ctx({'address': 'https://192.168.1.213:8765', 'fingerprint': ''}),
          dio: dio,
        ),
        throwsA(
          isA<PcStatsConfigurationException>().having(
            (e) => e.problem,
            'problem',
            PcStatsConfigurationProblem.fingerprintMissing,
          ),
        ),
      );
      expect(adapter.requests, isEmpty);
    });

    test(
      'maps HTTP errors including redirects and 401 to PcStatsHttpException',
      () async {
        for (final status in <int>[301, 401, 404, 405, 500]) {
          final adapter = _FakeAdapter(
            '{"error":"unexpected"}',
            status: status,
          );
          final dio = pcStatsDioWithAdapter(adapter);

          await expectLater(
            fetchPcStats(
              _ctx({'address': 'https://192.168.1.213:8765'}),
              dio: dio,
            ),
            throwsA(
              isA<PcStatsHttpException>().having(
                (e) => e.statusCode,
                'statusCode',
                status,
              ),
            ),
            reason: 'HTTP $status',
          );
        }
      },
    );

    test(
      'lets parser errors through for malformed or unsupported bodies',
      () async {
        final invalid = pcStatsDioWithAdapter(_FakeAdapter('{not json'));
        await expectLater(
          fetchPcStats(
            _ctx({'address': 'https://192.168.1.213:8765'}),
            dio: invalid,
          ),
          throwsA(isA<PcStatsFormatException>()),
        );

        final wrongSchema = pcStatsDioWithAdapter(_FakeAdapter('{"schema":2}'));
        await expectLater(
          fetchPcStats(
            _ctx({'address': 'https://192.168.1.213:8765'}),
            dio: wrongSchema,
          ),
          throwsA(isA<PcStatsUnsupportedSchemaException>()),
        );
      },
    );
  });

  group('fetchPcStatsHealth', () {
    test(
      'uses the fixed /v1/health path with optional Bearer and timeout',
      () async {
        final adapter = _FakeAdapter('{"status":"ok","version":"1.2.3"}');
        final dio = pcStatsDioWithAdapter(adapter);
        final health = await fetchPcStatsHealth(
          _ctx({
            'address': 'https://192.168.1.213:8765/',
            'token': 'test-only-fake-token',
          }),
          dio: dio,
        );

        expect(health.isOk, isTrue);
        expect(health.status, 'ok');
        expect(health.version, '1.2.3');
        final req = adapter.requests.single;
        expect(req.uri.toString(), 'https://192.168.1.213:8765/v1/health');
        expect(req.method, 'GET');
        expect(req.followRedirects, isFalse);
        expect(req.headers['Authorization'], 'Bearer test-only-fake-token');

        final anonymousAdapter = _FakeAdapter(
          '{"status":"ok","version":"1.2.3"}',
        );
        await fetchPcStatsHealth(
          _ctx({'address': 'https://192.168.1.213:8765'}),
          dio: pcStatsDioWithAdapter(anonymousAdapter),
        );
        expect(
          anonymousAdapter.requests.single.headers.containsKey('Authorization'),
          isFalse,
        );
      },
    );

    test(
      'maps auth, HTTP and malformed health bodies without exposing token',
      () async {
        await expectLater(
          fetchPcStatsHealth(
            _ctx({'address': 'https://192.168.1.213:8765'}),
            dio: pcStatsDioWithAdapter(_FakeAdapter('{}', status: 401)),
          ),
          throwsA(
            isA<PcStatsHttpException>().having(
              (e) => e.statusCode,
              'status',
              401,
            ),
          ),
        );
        await expectLater(
          fetchPcStatsHealth(
            _ctx({'address': 'https://192.168.1.213:8765'}),
            dio: pcStatsDioWithAdapter(_FakeAdapter('{"status":"ok"}')),
          ),
          throwsA(isA<PcStatsFormatException>()),
        );
        final failure = pcStatsErrorFor(const PcStatsHttpException(401));
        expect(failure.kind, PcStatsErrorKind.unauthorized);
        expect(failure.message, isNot(contains('test-only-fake-token')));
      },
    );
  });

  group('classification and thresholds', () {
    test('classifies every error condition to a distinct kind and message', () {
      final errors = <Object, PcStatsErrorKind>{
        const PcStatsConfigurationException.addressMissing():
            PcStatsErrorKind.configurationMissing,
        const PcStatsConfigurationException.addressInvalid():
            PcStatsErrorKind.configurationInvalid,
        const PcStatsConfigurationException.fingerprintMissing():
            PcStatsErrorKind.fingerprintMissing,
        const PcStatsConfigurationException.fingerprintInvalid():
            PcStatsErrorKind.fingerprintInvalid,
        const PcStatsTlsException(): PcStatsErrorKind.tls,
        const PcStatsTimeoutException(): PcStatsErrorKind.timeout,
        const PcStatsUnreachableException(): PcStatsErrorKind.unreachable,
        const PcStatsHttpException(401): PcStatsErrorKind.unauthorized,
        const PcStatsHttpException(500): PcStatsErrorKind.http,
        const PcStatsUnsupportedSchemaException(2):
            PcStatsErrorKind.unsupportedSchema,
        PcStatsFormatException('bad'): PcStatsErrorKind.invalidResponse,
      };
      final messages = <String>{};
      for (final entry in errors.entries) {
        final error = pcStatsErrorFor(entry.key);
        expect(error.kind, entry.value);
        messages.add(error.message);
      }
      expect(messages.length, errors.length);
      expect(
        pcStatsErrorFor(const PcStatsHttpException(401)).message,
        contains('token'),
      );
      expect(
        pcStatsErrorFor(const PcStatsHttpException(401)).message,
        isNot(contains('not-a-real-token')),
      );
    });

    test(
      'onboarding messages are British English and name the next action',
      () {
        expect(pcStatsMissingAddressMessage, contains('settings'));
        expect(
          pcStatsMissingAddressMessage,
          contains('https://192.168.1.213:8765'),
        );
        expect(pcStatsInvalidAddressMessage, contains('settings'));
        expect(
          pcStatsInvalidAddressMessage,
          contains('https://192.168.1.213:8765'),
        );
        expect(
          pcStatsMissingAddressMessage,
          isNot(pcStatsInvalidAddressMessage),
        );
        expect(pcStatsMissingFingerprintMessage, contains('SHA-256'));
        expect(pcStatsMissingFingerprintMessage, contains('settings'));
        expect(
          pcStatsMissingFingerprintMessage,
          contains('https://github.com/dms1e4/PFMonitor'),
        );
        expect(pcStatsInvalidFingerprintMessage, contains('64-character'));
        expect(
          pcStatsInvalidFingerprintMessage,
          isNot(pcStatsMissingFingerprintMessage),
        );
        expect(pcStatsLoadingMessage, contains('First reading'));
        expect(pcStatsTlsErrorMessage, contains("PC's certificate"));
        expect(pcStatsTlsErrorMessage, contains('fingerprint'));
        expect(
          pcStatsTlsErrorMessage,
          contains('https://github.com/dms1e4/PFMonitor'),
        );
        expect(pcStatsTlsErrorMessage, isNot(contains('install-panel-ca')));
        expect(pcStatsTlsErrorMessage, isNot(contains('trust store')));
        expect(pcStatsUnauthorizedMessage, contains('401'));
        expect(pcStatsUnauthorizedMessage, contains('token'));
        expect(pcStatsUnauthorizedMessage, contains('settings'));
        expect(pcStatsUnauthorizedMessage, contains('--rotate-token'));
        expect(pcStatsTimeoutMessage, contains('Timed out'));
        expect(pcStatsTimeoutMessage, contains('PC'));
        expect(pcStatsTimeoutMessage, contains('network'));
        expect(pcStatsUnreachableMessage, contains('firewall'));
        expect(pcStatsUnreachableMessage, contains('PC'));
        expect(pcStatsUnsupportedSchemaMessage, contains('Unsupported schema'));
        expect(pcStatsUnsupportedSchemaMessage, contains('update'));
        expect(pcStatsInvalidResponseMessage, contains('address'));
        expect(pcStatsInvalidResponseMessage, contains('version'));
        expect(pcStatsHttpErrorMessage(500), contains('HTTP 500'));
        expect(pcStatsHttpErrorMessage(404), contains('HTTP 404'));
        expect(pcStatsHttpErrorMessage(500), contains('address'));
        expect(pcStatsHttpErrorMessage(500), contains('version'));
        expect(pcStatsCpuTempUnavailableNote, 'CPU temperature unavailable');
        expect(
          pcStatsCpuTempUnavailableNote,
          isNot(contains('cpu_temp_unavailable')),
        );
        expect(pcStatsCpuTempUnavailableNote, isNot(contains('PawnIO')));
        expect(pcStatsCpuTempUnavailableNote, isNot(contains('ACL')));
        expect(pcStatsCpuTempUnavailableNote, isNot(contains('n/d')));
        expect(
          pcStatsCpuTempUnavailableTooltip,
          contains('cpu_temp_unavailable'),
        );
        expect(pcStatsCpuTempUnavailableTooltip, contains('PawnIO'));
        expect(pcStatsCpuTempUnavailableTooltip, contains('ACL'));
        expect(
          pcStatsCpuTempUnavailableTooltip,
          contains('install.ps1 -Verify'),
        );
        expect(
          pcStatsCpuTempUnavailableTooltip,
          contains('https://github.com/dms1e4/PFMonitor'),
        );
        expect(pcStatsVerifyConnectionLabel, 'Check connection');
        expect(pcStatsVerifyingMessage, contains('Checking connection'));
        final all = <String>{
          pcStatsMissingAddressMessage,
          pcStatsInvalidAddressMessage,
          pcStatsMissingFingerprintMessage,
          pcStatsInvalidFingerprintMessage,
          pcStatsLoadingMessage,
          pcStatsTlsErrorMessage,
          pcStatsUnauthorizedMessage,
          pcStatsTimeoutMessage,
          pcStatsUnreachableMessage,
          pcStatsUnsupportedSchemaMessage,
          pcStatsInvalidResponseMessage,
          pcStatsHttpErrorMessage(500),
        };
        expect(all.length, 12);
        for (final message in all) {
          for (final italian in <String>[
            'Aggiornato',
            'Lettura iniziale',
            'Verifica connessione',
            'Temperatura',
            'impostazioni',
            'non valido',
            'n/d',
          ]) {
            expect(message, isNot(contains(italian)), reason: message);
          }
        }
      },
    );

    test('uses widget.dms1e4_pc_stats tr keys and placeholders', () {
      L10n.instance.debugUse('xx', const {
        'widget.dms1e4_pc_stats.ageNow': 'NOW',
        'widget.dms1e4_pc_stats.ageSeconds': '{n} sec ago',
        'widget.dms1e4_pc_stats.ageMinutes': '{n} mins ago',
        'widget.dms1e4_pc_stats.ageHours': '{n} hrs ago',
        'widget.dms1e4_pc_stats.ageDays': '{n} days ago',
        'widget.dms1e4_pc_stats.updated': 'U {age}',
        'widget.dms1e4_pc_stats.lastData': 'L {age}',
        'widget.dms1e4_pc_stats.httpError': 'E {status}',
        'widget.dms1e4_pc_stats.connectionOk': 'C {version}',
        'widget.dms1e4_pc_stats.notAvailable': 'N/A',
        'widget.dms1e4_pc_stats.option.address.label': 'ADDR',
      });
      addTearDown(() => L10n.instance.debugUse('en-GB', const {}));
      expect(formatPcStatsAge(Duration.zero), 'NOW');
      expect(formatPcStatsAge(const Duration(seconds: 5)), '5 sec ago');
      expect(formatPcStatsAge(const Duration(minutes: 5)), '5 mins ago');
      expect(formatPcStatsAge(const Duration(hours: 5)), '5 hrs ago');
      expect(formatPcStatsAge(const Duration(days: 5)), '5 days ago');
      expect(
        pcStatsAgeLabel(const Duration(seconds: 5), stale: false),
        'U 5 sec ago',
      );
      expect(
        pcStatsAgeLabel(const Duration(seconds: 5), stale: true),
        'L 5 sec ago',
      );
      expect(pcStatsHttpErrorMessage(500), 'E 500');
      expect(
        pcStatsConnectionOkMessage(
          const PcStatsHealth(status: 'ok', version: '1.2.3'),
        ),
        'C 1.2.3',
      );
      expect(
        L10n.instance.t(
          'widget.dms1e4_pc_stats.option.address.label',
          'Address',
        ),
        'ADDR',
      );
    });

    test('temperature thresholds distinguish core and hotspot; usage thresholds apply', () {
      expect(pcStatsUsageLevel(null), PcStatsLevel.normal);
      expect(pcStatsUsageLevel(69.9), PcStatsLevel.normal);
      expect(pcStatsUsageLevel(70), PcStatsLevel.warn);
      expect(pcStatsUsageLevel(89.9), PcStatsLevel.warn);
      expect(pcStatsUsageLevel(90), PcStatsLevel.critical);

      expect(pcStatsTempLevel(null, tempKind: 'core'), PcStatsLevel.normal);
      expect(pcStatsTempLevel(74.9, tempKind: 'core'), PcStatsLevel.normal);
      expect(pcStatsTempLevel(75, tempKind: 'core'), PcStatsLevel.warn);
      expect(pcStatsTempLevel(85, tempKind: 'core'), PcStatsLevel.critical);
      expect(pcStatsTempLevel(88, tempKind: 'hotspot'), PcStatsLevel.normal);
      expect(pcStatsTempLevel(90, tempKind: 'hotspot'), PcStatsLevel.warn);
      expect(pcStatsTempLevel(100, tempKind: 'hotspot'), PcStatsLevel.critical);
      expect(pcStatsTempLevel(88, tempKind: null), PcStatsLevel.critical);
    });

    test('formats age and marks stale data as old', () {
      expect(formatPcStatsAge(Duration.zero), 'now');
      expect(formatPcStatsAge(const Duration(seconds: 1)), '1 s ago');
      expect(formatPcStatsAge(const Duration(seconds: 59)), '59 s ago');
      expect(formatPcStatsAge(const Duration(seconds: 60)), '1 min ago');
      expect(formatPcStatsAge(const Duration(minutes: 61)), '1 h ago');
      expect(formatPcStatsAge(const Duration(hours: 25)), '1 d ago');
      expect(formatPcStatsAge(const Duration(seconds: -5)), 'now');
      expect(
        pcStatsAgeLabel(const Duration(seconds: 5), stale: false),
        'Updated 5 s ago',
      );
      expect(
        pcStatsAgeLabel(const Duration(seconds: 45), stale: true),
        'Last data: 45 s ago',
      );
    });
  });

  group('cache', () {
    test('keeps up to 16 destinations and evicts the least recently used', () {
      var now = DateTime.utc(2026, 12, 19, 12);
      final cache = PcStatsCache(clock: () => now);
      expect(cache.capacity, 16);
      expect(pcStatsCache.capacity, 16);

      for (var i = 0; i < 16; i++) {
        cache.write(
          Uri.parse('https://192.168.1.$i:8765'),
          _snapshot(host: 'PC$i'),
        );
      }
      expect(cache.length, 16);
      expect(cache.keys.first, 'https://192.168.1.0:8765');

      // Reading promotes destination 0 so destination 1 is the oldest.
      expect(
        cache.read(Uri.parse('https://192.168.1.0:8765'))?.snapshot.host,
        'PC0',
      );
      expect(cache.keys.last, 'https://192.168.1.0:8765');

      cache.write(
        Uri.parse('https://192.168.1.16:8765'),
        _snapshot(host: 'PC16'),
      );
      expect(cache.length, 16);
      expect(cache.peek(Uri.parse('https://192.168.1.1:8765')), isNull);
      expect(cache.peek(Uri.parse('https://192.168.1.0:8765')), isNotNull);
      expect(cache.peek(Uri.parse('https://192.168.1.16:8765')), isNotNull);

      now = now.add(const Duration(seconds: 1));
      cache.write(
        Uri.parse('https://192.168.1.16:8765'),
        _snapshot(host: 'PC16-new'),
      );
      expect(cache.length, 16);
      expect(
        cache.peek(Uri.parse('https://192.168.1.16:8765'))?.snapshot.host,
        'PC16-new',
      );
    });

    test('keeps the last valid data fresh for 30 seconds and reports age', () {
      final t0 = DateTime.utc(2026, 12, 19, 12);
      final cache = PcStatsCache(clock: () => t0);
      final destination = Uri.parse('https://192.168.1.213:8765');
      cache.write(destination, _snapshot());

      final entry = cache.read(destination)!;
      expect(entry.age(t0), Duration.zero);
      expect(entry.age(t0.subtract(const Duration(seconds: 5))), Duration.zero);
      expect(entry.isFresh(t0.add(const Duration(seconds: 30))), isTrue);
      expect(entry.isFresh(t0.add(const Duration(seconds: 31))), isFalse);
      expect(
        entry.age(t0.add(const Duration(seconds: 31))),
        const Duration(seconds: 31),
      );

      cache.write(
        destination,
        _snapshot(cpuUsage: 55.0),
        at: t0.add(const Duration(seconds: 10)),
      );
      final updated = cache.read(destination)!;
      expect(updated.snapshot.cpu.usage, 55.0);
      expect(updated.fetchedAt, t0.add(const Duration(seconds: 10)));
    });
  });

  group('PC stats tile states', () {
    testWidgets(
      'shows missing and invalid configuration hints without fetching',
      (tester) async {
        var calls = 0;
        Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async {
          calls++;
          return PcStatsSnapshot.parse(_statsBody);
        }

        await tester.pumpWidget(
          _host(PcStatsTile(w: _ctx(), fetcher: fetcher)),
        );
        await _pumpFetch(tester);
        expect(calls, 0);
        expect(find.text(pcStatsMissingAddressMessage), findsOneWidget);
        expect(find.byKey(pcStatsVerifyKey), findsNothing);

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({'address': 'https://8.8.8.8:8765'}),
              fetcher: fetcher,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(calls, 0);
        expect(find.text(pcStatsInvalidAddressMessage), findsOneWidget);
        expect(find.byKey(pcStatsVerifyKey), findsNothing);

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({'address': 'http://192.168.1.213:8765'}),
              fetcher: fetcher,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(calls, 0);
        expect(find.text(pcStatsInvalidAddressMessage), findsOneWidget);
        expect(find.byKey(pcStatsVerifyKey), findsNothing);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'shows actionable missing and invalid fingerprint states without fetching',
      (tester) async {
        var calls = 0;
        var healthCalls = 0;
        Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async {
          calls++;
          return PcStatsSnapshot.parse(_statsBody);
        }

        Future<PcStatsHealth> healthFetcher(DashboardWidgetContext w) async {
          healthCalls++;
          return const PcStatsHealth(status: 'ok', version: '1.0.0');
        }

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.213:8765',
                'fingerprint': '',
              }),
              fetcher: fetcher,
              healthFetcher: healthFetcher,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(calls, 0);
        expect(healthCalls, 0);
        expect(find.text(pcStatsMissingFingerprintMessage), findsOneWidget);
        expect(find.byKey(pcStatsVerifyKey), findsNothing);

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.213:8765',
                'fingerprint': 'not-a-fingerprint',
              }),
              fetcher: fetcher,
              healthFetcher: healthFetcher,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(calls, 0);
        expect(healthCalls, 0);
        expect(find.text(pcStatsInvalidFingerprintMessage), findsOneWidget);
        expect(find.byKey(pcStatsVerifyKey), findsNothing);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'shows loading first and then complete data after the first frame',
      (tester) async {
        final completer = Completer<PcStatsSnapshot>();
        var calls = 0;
        final cache = PcStatsCache();
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.213:8765',
                'name': 'Studio',
              }),
              cache: cache,
              fetcher: (_) {
                calls++;
                return completer.future;
              },
            ),
          ),
        );
        await tester.pump();
        expect(calls, 1);
        expect(find.text(pcStatsLoadingMessage), findsOneWidget);
        expect(find.text('Studio'), findsOneWidget);

        completer.complete(PcStatsSnapshot.parse(_statsBody));
        await _pumpFetch(tester);

        expect(find.text('Studio'), findsOneWidget);
        expect(find.text('12%'), findsOneWidget);
        expect(find.text('54 °C'), findsOneWidget);
        expect(find.text('33%'), findsOneWidget);
        expect(find.text('61 °C'), findsOneWidget);
        expect(find.text(pcStatsLoadingMessage), findsNothing);
        expect(cache.length, 1);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('starts a fresh request when the pinned fingerprint changes', (
      tester,
    ) async {
      var calls = 0;
      final cache = PcStatsCache();
      Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async {
        calls++;
        return PcStatsSnapshot.parse(_statsBody);
      }

      await tester.pumpWidget(
        _host(
          PcStatsTile(
            w: _ctx({
              'address': 'https://192.168.1.213:8765',
              'fingerprint': _fakeFingerprint,
            }),
            cache: cache,
            fetcher: fetcher,
          ),
        ),
      );
      await _pumpFetch(tester);
      expect(calls, 1);

      await tester.pumpWidget(
        _host(
          PcStatsTile(
            w: _ctx({
              'address': 'https://192.168.1.213:8765',
              'fingerprint': _fakeFingerprint.toUpperCase(),
            }),
            cache: cache,
            fetcher: fetcher,
          ),
        ),
      );
      await _pumpFetch(tester);
      expect(calls, 2);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('never fetches in build and polls while visible', (
      tester,
    ) async {
      var calls = 0;
      final cache = PcStatsCache();
      Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async {
        calls++;
        return PcStatsSnapshot.parse(_statsBody);
      }

      await tester.pumpWidget(
        _host(
          PcStatsTile(
            w: _ctx({'address': 'https://192.168.1.213:8765', 'refresh': '2'}),
            cache: cache,
            fetcher: fetcher,
          ),
        ),
      );
      await _pumpFetch(tester);
      expect(calls, 1);

      // Rebuilding with the same settings does not start another request.
      await tester.pumpWidget(
        _host(
          PcStatsTile(
            w: _ctx({'address': 'https://192.168.1.213:8765', 'refresh': '2'}),
            cache: cache,
            fetcher: fetcher,
          ),
        ),
      );
      await tester.pump();
      expect(calls, 1);

      await tester.pump(const Duration(seconds: 2));
      await _pumpFetch(tester);
      expect(calls, 2);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'polls only while visible and fetches immediately on reappearance',
      (tester) async {
        var calls = 0;
        final cache = PcStatsCache();
        Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async {
          calls++;
          return PcStatsSnapshot.parse(_statsBody);
        }

        final options = {
          'address': 'https://192.168.1.213:8765',
          'refresh': '5',
        };
        await tester.pumpWidget(
          _host(
            PcStatsTile(w: _ctx(options), cache: cache, fetcher: fetcher),
            shown: false,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 12));
        expect(calls, 0);

        await tester.pumpWidget(
          _host(
            PcStatsTile(w: _ctx(options), cache: cache, fetcher: fetcher),
            shown: true,
          ),
        );
        await _pumpFetch(tester);
        expect(calls, 1);

        await tester.pumpWidget(
          _host(
            PcStatsTile(w: _ctx(options), cache: cache, fetcher: fetcher),
            shown: false,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 12));
        expect(calls, 1);

        await tester.pumpWidget(
          _host(
            PcStatsTile(w: _ctx(options), cache: cache, fetcher: fetcher),
            shown: true,
          ),
        );
        await _pumpFetch(tester);
        expect(calls, 2);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('honours the refresh choice', (tester) async {
      var calls = 0;
      final cache = PcStatsCache();
      Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async {
        calls++;
        return PcStatsSnapshot.parse(_statsBody);
      }

      await tester.pumpWidget(
        _host(
          PcStatsTile(
            w: _ctx({'address': 'https://192.168.1.213:8765', 'refresh': '5'}),
            cache: cache,
            fetcher: fetcher,
          ),
        ),
      );
      await _pumpFetch(tester);
      expect(calls, 1);
      await tester.pump(const Duration(seconds: 4));
      expect(calls, 1);
      await tester.pump(const Duration(seconds: 1));
      await _pumpFetch(tester);
      expect(calls, 2);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('shows n/a for missing metrics without false alarms', (
      tester,
    ) async {
      final cache = PcStatsCache();
      await tester.pumpWidget(
        _host(
          PcStatsTile(
            w: _ctx({'address': 'https://192.168.1.213:8765'}),
            cache: cache,
            fetcher: (_) async => PcStatsSnapshot.parse(_missingCpuTempBody),
          ),
        ),
      );
      await _pumpFetch(tester);

      expect(find.text('SIMONE'), findsOneWidget);
      expect(find.text('3%'), findsOneWidget);
      expect(find.text('n/a'), findsOneWidget);
      expect(find.text('1%'), findsOneWidget);
      expect(find.text('35 °C'), findsOneWidget);
      expect(find.byKey(pcStatsErrorKey), findsNothing);
      expect(find.byKey(pcStatsNoticeKey), findsOneWidget);
      expect(find.text(pcStatsCpuTempUnavailableNote), findsOneWidget);
      expect(find.text('CPU temperature unavailable'), findsOneWidget);
      expect(find.textContaining('cpu_temp_unavailable'), findsNothing);
      expect(find.textContaining('PawnIO'), findsNothing);
      expect(find.textContaining('ACL'), findsNothing);
      expect(find.text(pcStatsCpuTempUnavailableTooltip), findsNothing);
      final noticeTooltip = tester.widget<Tooltip>(
        find.ancestor(
          of: find.byKey(pcStatsNoticeKey),
          matching: find.byType(Tooltip),
        ),
      );
      expect(noticeTooltip.message, pcStatsCpuTempUnavailableTooltip);
      await tester.longPress(find.byKey(pcStatsNoticeKey));
      await tester.pumpAndSettle();
      expect(find.text(pcStatsCpuTempUnavailableTooltip), findsOneWidget);

      await tester.pumpWidget(const SizedBox());

      await tester.pumpWidget(
        _host(
          PcStatsTile(
            w: _ctx({'address': 'https://192.168.1.214:8765'}),
            cache: cache,
            fetcher: (_) async => PcStatsSnapshot.parse(_allNullBody),
          ),
        ),
      );
      await _pumpFetch(tester);
      expect(find.text('n/a'), findsNWidgets(4));
      expect(find.byKey(pcStatsErrorKey), findsNothing);
      expect(find.byKey(pcStatsNoticeKey), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'distinguishes TLS, unreachable, timeout, auth, response and schema errors',
      (tester) async {
        final cases = <Object, String>{
          const PcStatsTlsException(): pcStatsTlsErrorMessage,
          const PcStatsUnreachableException(): pcStatsUnreachableMessage,
          const PcStatsTimeoutException(): pcStatsTimeoutMessage,
          const PcStatsHttpException(401): pcStatsUnauthorizedMessage,
          const PcStatsHttpException(500): pcStatsHttpErrorMessage(500),
          const PcStatsUnsupportedSchemaException(2):
              pcStatsUnsupportedSchemaMessage,
          PcStatsFormatException('bad'): pcStatsInvalidResponseMessage,
        };
        for (final entry in cases.entries) {
          await tester.pumpWidget(
            _host(
              PcStatsTile(
                w: _ctx({'address': 'https://192.168.1.213:8765'}),
                cache: PcStatsCache(),
                fetcher: (_) async => throw entry.key,
              ),
            ),
          );
          await _pumpFetch(tester);
          expect(
            find.text(entry.value),
            findsOneWidget,
            reason: entry.key.runtimeType.toString(),
          );
          await tester.pumpWidget(const SizedBox());
        }
      },
    );

    testWidgets(
      'keeps the last valid data on error and recovers on the next success',
      (tester) async {
        var fail = false;
        var calls = 0;
        final cache = PcStatsCache();
        final t0 = DateTime.utc(2026, 12, 19, 12);
        Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async {
          calls++;
          if (fail) throw const PcStatsTlsException();
          return PcStatsSnapshot.parse(
            calls == 1 ? _statsBody : _statsBody.replaceFirst('12.4', '55.0'),
          );
        }

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.213:8765',
                'refresh': '2',
              }),
              cache: cache,
              clock: () => t0,
              fetcher: fetcher,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(find.text('12%'), findsOneWidget);

        fail = true;
        await tester.pump(const Duration(seconds: 2));
        await _pumpFetch(tester);
        expect(find.text('12%'), findsOneWidget);
        expect(find.text('54 °C'), findsOneWidget);
        expect(find.text(pcStatsTlsErrorMessage), findsOneWidget);
        expect(find.byKey(pcStatsErrorKey), findsOneWidget);
        expect(
          cache
              .read(Uri.parse('https://192.168.1.213:8765'))
              ?.snapshot
              .cpu
              .usage,
          12.4,
        );

        fail = false;
        await tester.pump(const Duration(seconds: 2));
        await _pumpFetch(tester);
        expect(find.text('55%'), findsOneWidget);
        expect(find.byKey(pcStatsErrorKey), findsNothing);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('attenuates stale data with its age', (tester) async {
      final cache = PcStatsCache();
      var now = DateTime.utc(2026, 12, 19, 12);
      var fail = false;
      var calls = 0;
      Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async {
        calls++;
        if (fail) throw const PcStatsUnreachableException();
        return PcStatsSnapshot.parse(_statsBody);
      }

      await tester.pumpWidget(
        _host(
          PcStatsTile(
            w: _ctx({'address': 'https://192.168.1.213:8765', 'refresh': '2'}),
            cache: cache,
            clock: () => now,
            fetcher: fetcher,
          ),
        ),
      );
      await _pumpFetch(tester);
      expect(calls, 1);
      expect(
        tester.widget<Opacity>(find.byKey(pcStatsMetricsKey)).opacity,
        1.0,
      );
      expect(find.text('Updated now'), findsOneWidget);

      fail = true;
      now = now.add(const Duration(seconds: 30));
      await tester.pump(const Duration(seconds: 2));
      await _pumpFetch(tester);
      expect(
        tester.widget<Opacity>(find.byKey(pcStatsMetricsKey)).opacity,
        1.0,
      );
      expect(find.text('Updated 30 s ago'), findsOneWidget);

      now = now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 2));
      await _pumpFetch(tester);
      expect(
        tester.widget<Opacity>(find.byKey(pcStatsMetricsKey)).opacity,
        0.55,
      );
      expect(find.text('Last data: 31 s ago'), findsOneWidget);
      expect(find.text('12%'), findsOneWidget);
      expect(find.text(pcStatsUnreachableMessage), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'reads and writes the in-memory cache across tiles and errors',
      (tester) async {
        final cache = PcStatsCache();
        final t0 = DateTime.utc(2026, 12, 19, 12);
        final options = {'address': 'https://192.168.1.213:8765'};
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx(options),
              cache: cache,
              clock: () => t0,
              fetcher: (_) async => PcStatsSnapshot.parse(_statsBody),
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(find.text('12%'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        final t1 = t0.add(const Duration(seconds: 40));
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx(options),
              cache: cache,
              clock: () => t1,
              fetcher: (_) async => throw const PcStatsUnreachableException(),
            ),
          ),
        );
        await tester.pump();
        // Cached data is visible immediately (stale), then the error keeps it.
        expect(find.text('12%'), findsOneWidget);
        expect(find.text('Last data: 40 s ago'), findsOneWidget);
        await _pumpFetch(tester);
        expect(find.text('12%'), findsOneWidget);
        expect(find.text(pcStatsUnreachableMessage), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'switches destination immediately and ignores stale responses',
      (tester) async {
        final cache = PcStatsCache();
        final now = DateTime.utc(2026, 12, 19, 12);
        final oldAddress = 'https://192.168.1.10:8765';
        final newAddress = 'https://192.168.1.11:8765';
        cache.write(
          Uri.parse(newAddress),
          PcStatsSnapshot.parse(_statsBody.replaceFirst('12.4', '77.0')),
          at: now,
        );

        final newCompleter = Completer<PcStatsSnapshot>();
        var calls = 0;
        Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async {
          calls++;
          if (w.option<String>('address', '') == oldAddress) {
            return PcStatsSnapshot.parse(_statsBody);
          }
          return newCompleter.future;
        }

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({'address': oldAddress}),
              cache: cache,
              clock: () => now,
              fetcher: fetcher,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(find.text('12%'), findsOneWidget);

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({'address': newAddress}),
              cache: cache,
              clock: () => now,
              fetcher: fetcher,
            ),
          ),
        );
        await tester.pump();
        expect(find.text('77%'), findsOneWidget);
        await _pumpFetch(tester);
        expect(calls, 2);
        newCompleter.complete(
          PcStatsSnapshot.parse(_statsBody.replaceFirst('12.4', '88.0')),
        );
        await _pumpFetch(tester);
        expect(find.text('88%'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('never shows the token in the tile', (tester) async {
      const fakeToken = 'fake-token-for-tests-only';
      final cache = PcStatsCache();
      await tester.pumpWidget(
        _host(
          PcStatsTile(
            w: _ctx({
              'address': 'https://192.168.1.213:8765',
              'token': fakeToken,
            }),
            cache: cache,
            fetcher: (_) async => PcStatsSnapshot.parse(_statsBody),
          ),
        ),
      );
      await _pumpFetch(tester);
      expect(find.textContaining(fakeToken), findsNothing);
      expect(find.text('12%'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'manual connection check uses /v1/health only on tap and leaves polling alone',
      (tester) async {
        var statsCalls = 0;
        var healthCalls = 0;
        var failStats = true;
        final cache = PcStatsCache();
        const health = PcStatsHealth(status: 'ok', version: '1.0.0');
        Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async {
          statsCalls++;
          if (failStats) throw const PcStatsUnreachableException();
          return PcStatsSnapshot.parse(_statsBody);
        }

        Future<PcStatsHealth> healthFetcher(DashboardWidgetContext w) async {
          healthCalls++;
          return health;
        }

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.213:8765',
                'refresh': '2',
                'token': 'fake-token-for-tests-only',
              }),
              cache: cache,
              fetcher: fetcher,
              healthFetcher: healthFetcher,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(statsCalls, 1);
        expect(healthCalls, 0);
        expect(find.byKey(pcStatsVerifyKey), findsOneWidget);

        await tester.tap(find.byKey(pcStatsVerifyKey));
        await tester.pump();
        await tester.pump();
        expect(healthCalls, 1);
        expect(statsCalls, 1);
        expect(find.text(pcStatsConnectionOkMessage(health)), findsOneWidget);
        expect(find.textContaining('fake-token-for-tests-only'), findsNothing);

        // The regular refresh timer still fires once and only once.
        await tester.pump(const Duration(seconds: 2));
        await _pumpFetch(tester);
        expect(statsCalls, 2);
        expect(healthCalls, 1);

        failStats = false;
        await tester.pump(const Duration(seconds: 2));
        await _pumpFetch(tester);
        expect(statsCalls, 3);
        expect(find.text('12%'), findsOneWidget);
        expect(find.byKey(pcStatsVerifyKey), findsNothing);
        expect(healthCalls, 1);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'manual connection check reports health errors and does nothing while hidden',
      (tester) async {
        var healthCalls = 0;
        final cache = PcStatsCache();
        Future<PcStatsHealth> failingHealth(DashboardWidgetContext w) async {
          healthCalls++;
          throw const PcStatsHttpException(401);
        }

        Future<PcStatsSnapshot> failingStats(DashboardWidgetContext w) async {
          throw const PcStatsUnreachableException();
        }

        final options = {'address': 'https://192.168.1.213:8765'};
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx(options),
              cache: cache,
              fetcher: failingStats,
              healthFetcher: failingHealth,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(find.byKey(pcStatsVerifyKey), findsOneWidget);

        await tester.tap(find.byKey(pcStatsVerifyKey));
        await tester.pump();
        await tester.pump();
        expect(healthCalls, 1);
        expect(find.text(pcStatsUnreachableMessage), findsOneWidget);
        expect(find.text(pcStatsUnauthorizedMessage), findsOneWidget);
        expect(find.textContaining('test-only-fake-token'), findsNothing);

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx(options),
              cache: cache,
              fetcher: failingStats,
              healthFetcher: failingHealth,
            ),
            shown: false,
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(pcStatsVerifyKey));
        await tester.pump();
        await tester.pump();
        expect(healthCalls, 1);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'reuses one owned client for polling and health checks and closes it in dispose',
      (tester) async {
        final adapter = _FakeAdapter(
          _statsBody,
          statusForPath: (path) => path == '/v1/health' ? 200 : 500,
          bodyForPath: (path) => path == '/v1/health'
              ? '{"status":"ok","version":"1.0.0"}'
              : '{"error":"internal"}',
        );
        final created = <Dio>[];
        Dio factory(Uri base, String pin) {
          final dio = pcStatsDioWithAdapter(adapter);
          dio.options.connectTimeout = pcStatsConnectTimeout;
          dio.options.receiveTimeout = pcStatsReceiveTimeout;
          created.add(dio);
          return dio;
        }

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.213:8765',
                'refresh': '2',
              }),
              cache: PcStatsCache(),
              clientFactory: factory,
            ),
          ),
        );
        await _pumpHttpFetch(tester);

        expect(created, hasLength(1));
        expect(adapter.requests, hasLength(1));
        expect(adapter.requests.single.uri.path, '/v1/stats');
        expect(adapter.closeCalls, 0);
        expect(find.byKey(pcStatsVerifyKey), findsOneWidget);

        await tester.tap(find.byKey(pcStatsVerifyKey));
        await _pumpHttpFetch(tester);
        expect(created, hasLength(1));
        expect(adapter.requests, hasLength(2));
        expect(adapter.requests.last.uri.path, '/v1/health');
        expect(
          find.text(
            pcStatsConnectionOkMessage(
              const PcStatsHealth(status: 'ok', version: '1.0.0'),
            ),
          ),
          findsOneWidget,
        );

        await tester.pump(const Duration(seconds: 2));
        await _pumpHttpFetch(tester);
        expect(created, hasLength(1));
        expect(adapter.requests, hasLength(3));
        expect(adapter.requests.last.uri.path, '/v1/stats');
        expect(adapter.closeCalls, 0);

        await tester.pumpWidget(const SizedBox());
        expect(adapter.closeCalls, 1);
        expect(adapter.closed, isTrue);
        expect(adapter.closedWithForce, isTrue);
      },
    );

    testWidgets(
      'recreates the client only for address or fingerprint changes and closes the old one',
      (tester) async {
        final adapters = <_FakeAdapter>[];
        final created = <Dio>[];
        Dio factory(Uri base, String pin) {
          final adapter = _FakeAdapter(
            _statsBody,
            bodyForPath: (path) => path == '/v1/health'
                ? '{"status":"ok","version":"1.0.0"}'
                : _statsBody,
          );
          adapters.add(adapter);
          final dio = pcStatsDioWithAdapter(adapter);
          created.add(dio);
          return dio;
        }

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.10:8765',
                'token': 'first-test-token',
              }),
              cache: PcStatsCache(),
              clientFactory: factory,
            ),
          ),
        );
        await _pumpHttpFetch(tester);
        expect(created, hasLength(1));
        expect(adapters.single.requests, hasLength(1));

        // Token and refresh changes reuse the same client.
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.10:8765',
                'token': 'second-test-token',
                'refresh': '5',
              }),
              cache: PcStatsCache(),
              clientFactory: factory,
            ),
          ),
        );
        await _pumpHttpFetch(tester);
        expect(created, hasLength(1));
        expect(adapters.single.requests, hasLength(2));
        expect(
          adapters.single.requests.last.headers['Authorization'],
          'Bearer second-test-token',
        );

        // The same fingerprint in a different input format reuses the client.
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.10:8765',
                'token': 'second-test-token',
                'refresh': '5',
                'fingerprint': _fakeFingerprint.toUpperCase(),
              }),
              cache: PcStatsCache(),
              clientFactory: factory,
            ),
          ),
        );
        await _pumpHttpFetch(tester);
        expect(created, hasLength(1));
        expect(adapters.single.requests, hasLength(3));
        expect(adapters.single.closeCalls, 0);

        // A different fingerprint closes the old client and creates a new one.
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.10:8765',
                'token': 'second-test-token',
                'refresh': '5',
                'fingerprint': _fakeFingerprint2,
              }),
              cache: PcStatsCache(),
              clientFactory: factory,
            ),
          ),
        );
        await _pumpHttpFetch(tester);
        expect(created, hasLength(2));
        expect(adapters[0].closeCalls, 1);
        expect(adapters[0].closedWithForce, isTrue);
        expect(adapters[1].requests, hasLength(1));

        // A different address closes the second client and creates a third.
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://192.168.1.11:8765',
                'token': 'second-test-token',
                'refresh': '5',
                'fingerprint': _fakeFingerprint2,
              }),
              cache: PcStatsCache(),
              clientFactory: factory,
            ),
          ),
        );
        await _pumpHttpFetch(tester);
        expect(created, hasLength(3));
        expect(adapters[1].closeCalls, 1);
        expect(adapters[1].closedWithForce, isTrue);
        expect(adapters[2].requests, hasLength(1));

        // An invalid address closes the current client and creates no new one.
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({
                'address': 'https://127.0.0.1:8765',
                'fingerprint': _fakeFingerprint2,
              }),
              cache: PcStatsCache(),
              clientFactory: factory,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(created, hasLength(3));
        expect(adapters[2].closeCalls, 1);
        expect(find.text(pcStatsInvalidAddressMessage), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        expect(adapters.map((adapter) => adapter.closeCalls).toList(), [
          1,
          1,
          1,
        ]);
      },
    );

    testWidgets(
      'does not create a client for invalid configuration or injected fetchers',
      (tester) async {
        var created = 0;
        Dio factory(Uri base, String pin) {
          created++;
          return pcStatsDioWithAdapter(_FakeAdapter(_statsBody));
        }

        Future<PcStatsSnapshot> fetcher(DashboardWidgetContext w) async =>
            PcStatsSnapshot.parse(_statsBody);
        Future<PcStatsHealth> healthFetcher(DashboardWidgetContext w) async =>
            const PcStatsHealth(status: 'ok', version: '1.0.0');

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({'address': 'https://127.0.0.1:8765'}),
              cache: PcStatsCache(),
              fetcher: fetcher,
              healthFetcher: healthFetcher,
              clientFactory: factory,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(created, 0);
        expect(find.text(pcStatsInvalidAddressMessage), findsOneWidget);

        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({'address': 'https://192.168.1.213:8765'}),
              cache: PcStatsCache(),
              fetcher: fetcher,
              healthFetcher: healthFetcher,
              clientFactory: factory,
            ),
          ),
        );
        await _pumpFetch(tester);
        expect(created, 0);
        expect(find.text('12%'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  group('responsive layout', () {
    final sizes = <String, Size>{
      '2x2': const Size(220, 190),
      '3x2': const Size(330, 190),
      '4x3': const Size(440, 300),
    };

    for (final entry in sizes.entries) {
      for (final scale in <double>[1.0, 1.6, 2.0]) {
        testWidgets(
          'fits ${entry.key} with text scale $scale without overflow',
          (tester) async {
            final cache = PcStatsCache();
            await tester.pumpWidget(
              _host(
                PcStatsTile(
                  w: _ctx({
                    'address': 'https://192.168.1.213:8765',
                    'name': 'PC Studio Principale',
                  }),
                  cache: cache,
                  fetcher: (_) async =>
                      PcStatsSnapshot.parse(_longNamesStatsBody),
                ),
                size: entry.value,
                textScale: scale,
              ),
            );
            await _pumpFetch(tester);
            expect(
              tester.takeException(),
              isNull,
              reason: '${entry.key} @ $scale',
            );
            expect(find.text('12%'), findsOneWidget);
            expect(find.text('61 °C'), findsOneWidget);
            expect(find.text('PC Studio Principale'), findsOneWidget);
            await tester.pumpWidget(const SizedBox());
          },
        );
      }
    }

    const extremeSizes = <String, Size>{
      '4x2': Size(440, 190),
      '6x2': Size(660, 190),
      '12x2': Size(1320, 190),
      '2x4': Size(220, 380),
      '2x6': Size(220, 570),
      '2x8': Size(220, 760),
      '12x8': Size(1800, 1100),
    };

    for (final entry in extremeSizes.entries) {
      for (final scale in <double>[1.0, 1.6, 2.0]) {
        testWidgets(
          'fits extreme ${entry.key} with text scale $scale and long names',
          (tester) async {
            tester.view.physicalSize = Size(
              entry.value.width + 40,
              entry.value.height + 40,
            );
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            final cache = PcStatsCache();
            await tester.pumpWidget(
              _host(
                PcStatsTile(
                  w: _ctx({
                    'address': 'https://192.168.1.213:8765',
                    'name': 'PC Studio Principale',
                  }),
                  cache: cache,
                  fetcher: (_) async =>
                      PcStatsSnapshot.parse(_longNamesStatsBody),
                ),
                size: entry.value,
                textScale: scale,
              ),
            );
            await _pumpFetch(tester);
            expect(
              tester.takeException(),
              isNull,
              reason: '${entry.key} @ $scale',
            );
            expect(find.text('12%'), findsOneWidget);
            expect(find.text('54 °C'), findsOneWidget);
            expect(find.text('33%'), findsOneWidget);
            expect(find.text('61 °C'), findsOneWidget);
            expect(find.text('PC Studio Principale'), findsOneWidget);
            await tester.pumpWidget(const SizedBox());
          },
        );
      }
    }

    testWidgets(
      'places metrics side by side on wide tiles and stacked on tall tiles',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        Future<void> pumpAt(Size size) async {
          await tester.pumpWidget(
            _host(
              PcStatsTile(
                w: _ctx({'address': 'https://192.168.1.213:8765'}),
                cache: PcStatsCache(),
                fetcher: (_) async =>
                    PcStatsSnapshot.parse(_longNamesStatsBody),
              ),
              size: size,
            ),
          );
          await _pumpFetch(tester);
          expect(tester.takeException(), isNull);
        }

        await pumpAt(const Size(660, 190));
        final wideCpu = tester.getCenter(find.text('12%'));
        final wideGpu = tester.getCenter(find.text('33%'));
        expect(wideGpu.dx, greaterThan(wideCpu.dx + 100));
        expect((wideGpu.dy - wideCpu.dy).abs(), lessThan(4));

        await tester.pumpWidget(const SizedBox());
        await pumpAt(const Size(220, 570));
        final tallCpu = tester.getCenter(find.text('12%'));
        final tallGpu = tester.getCenter(find.text('33%'));
        expect(tallGpu.dy, greaterThan(tallCpu.dy + 80));
        expect((tallCpu.dx - tallGpu.dx).abs(), lessThan(4));

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'fits every state at extreme wide and tall sizes without overflow',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const sizes = <Size>[Size(880, 190), Size(220, 570)];
        const scales = <double>[1.0, 2.0];
        final errorCases = <Object>[
          const PcStatsTlsException(),
          const PcStatsUnreachableException(),
          const PcStatsTimeoutException(),
          const PcStatsHttpException(401),
          const PcStatsHttpException(500),
          const PcStatsUnsupportedSchemaException(2),
          PcStatsFormatException('bad'),
        ];
        final health = const PcStatsHealth(status: 'ok', version: '1.0.0');

        Future<void> clear() async {
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        }

        for (final size in sizes) {
          for (final scale in scales) {
            final reason = '${size.width}x${size.height} @ $scale';

            await tester.pumpWidget(
              _host(
                PcStatsTile(w: _ctx(), cache: PcStatsCache()),
                size: size,
                textScale: scale,
              ),
            );
            await _pumpFetch(tester);
            expect(tester.takeException(), isNull, reason: reason);
            expect(find.text(pcStatsMissingAddressMessage), findsOneWidget);
            await clear();

            await tester.pumpWidget(
              _host(
                PcStatsTile(
                  w: _ctx({'address': 'http://192.168.1.213:8765'}),
                  cache: PcStatsCache(),
                ),
                size: size,
                textScale: scale,
              ),
            );
            await _pumpFetch(tester);
            expect(tester.takeException(), isNull, reason: reason);
            expect(find.text(pcStatsInvalidAddressMessage), findsOneWidget);
            await clear();

            final pending = Completer<PcStatsSnapshot>();
            await tester.pumpWidget(
              _host(
                PcStatsTile(
                  w: _ctx({'address': 'https://192.168.1.213:8765'}),
                  cache: PcStatsCache(),
                  fetcher: (_) => pending.future,
                ),
                size: size,
                textScale: scale,
              ),
            );
            await tester.pump();
            await tester.pump();
            expect(tester.takeException(), isNull, reason: reason);
            expect(find.text(pcStatsLoadingMessage), findsOneWidget);
            pending.complete(PcStatsSnapshot.parse(_statsBody));
            await _pumpFetch(tester);
            expect(find.text('12%'), findsOneWidget);
            await clear();

            for (final error in errorCases) {
              await tester.pumpWidget(
                _host(
                  PcStatsTile(
                    w: _ctx({'address': 'https://192.168.1.213:8765'}),
                    cache: PcStatsCache(),
                    fetcher: (_) async => throw error,
                    healthFetcher: (_) async => health,
                  ),
                  size: size,
                  textScale: scale,
                ),
              );
              await _pumpFetch(tester);
              expect(
                tester.takeException(),
                isNull,
                reason: '$reason ${error.runtimeType}',
              );
              expect(find.text(pcStatsErrorFor(error).message), findsOneWidget);
              expect(find.byKey(pcStatsVerifyKey), findsOneWidget);
              if (error is PcStatsTlsException) {
                await tester.tap(find.byKey(pcStatsVerifyKey));
                await tester.pump();
                await tester.pump();
                expect(
                  tester.takeException(),
                  isNull,
                  reason: '$reason verify',
                );
                expect(find.byKey(pcStatsVerifyResultKey), findsOneWidget);
                expect(
                  find.text(pcStatsConnectionOkMessage(health)),
                  findsOneWidget,
                );
              }
              await clear();
            }

            await tester.pumpWidget(
              _host(
                PcStatsTile(
                  w: _ctx({'address': 'https://192.168.1.213:8765'}),
                  cache: PcStatsCache(),
                  fetcher: (_) async => PcStatsSnapshot.parse(_allNullBody),
                ),
                size: size,
                textScale: scale,
              ),
            );
            await _pumpFetch(tester);
            expect(tester.takeException(), isNull, reason: reason);
            expect(find.text('n/a'), findsNWidgets(4));
            expect(find.byKey(pcStatsNoticeKey), findsOneWidget);
            await clear();

            final cachedDestination = Uri.parse('https://192.168.1.214:8765');
            final t0 = DateTime.utc(2026, 12, 19, 12);
            final cache = PcStatsCache();
            cache.write(
              cachedDestination,
              PcStatsSnapshot.parse(_missingCpuTempBody),
              at: t0,
            );
            await tester.pumpWidget(
              _host(
                PcStatsTile(
                  w: _ctx({'address': cachedDestination.toString()}),
                  cache: cache,
                  clock: () => t0.add(const Duration(seconds: 31)),
                  fetcher: (_) async =>
                      throw const PcStatsUnreachableException(),
                ),
                size: size,
                textScale: scale,
              ),
            );
            await _pumpFetch(tester);
            expect(tester.takeException(), isNull, reason: reason);
            expect(
              tester.widget<Opacity>(find.byKey(pcStatsMetricsKey)).opacity,
              0.55,
            );
            expect(find.text('3%'), findsOneWidget);
            expect(find.text('n/a'), findsOneWidget);
            expect(find.byKey(pcStatsErrorKey), findsOneWidget);
            expect(find.byKey(pcStatsNoticeKey), findsOneWidget);
            expect(find.text('Last data: 31 s ago'), findsOneWidget);
            await clear();
          }
        }
      },
    );

    testWidgets(
      'shows the simple CPU temperature note across sizes and text scales',
      (tester) async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const sizes = <String, Size>{
          '2x2': Size(220, 190),
          '3x3': Size(360, 340),
          '4x2': Size(440, 190),
          '6x2': Size(660, 190),
          '12x2': Size(1320, 190),
          '2x4': Size(220, 380),
          '2x6': Size(220, 570),
          '2x8': Size(220, 760),
          '12x8': Size(1800, 1100),
        };
        for (final entry in sizes.entries) {
          tester.view.physicalSize = Size(
            entry.value.width + 40,
            entry.value.height + 40,
          );
          tester.view.devicePixelRatio = 1.0;
          for (final scale in <double>[1.0, 1.6, 2.0]) {
            final reason = '${entry.key} @ $scale';
            await tester.pumpWidget(
              _host(
                PcStatsTile(
                  w: _ctx({'address': 'https://192.168.1.213:8765'}),
                  cache: PcStatsCache(),
                  fetcher: (_) async =>
                      PcStatsSnapshot.parse(_missingCpuTempBody),
                ),
                size: entry.value,
                textScale: scale,
              ),
            );
            await _pumpFetch(tester);
            expect(tester.takeException(), isNull, reason: reason);
            expect(find.text('3%'), findsOneWidget, reason: reason);
            expect(find.text('n/a'), findsOneWidget, reason: reason);
            expect(find.text('1%'), findsOneWidget, reason: reason);
            expect(find.text('35 °C'), findsOneWidget, reason: reason);
            expect(find.byKey(pcStatsErrorKey), findsNothing, reason: reason);
            expect(find.byKey(pcStatsNoticeKey), findsOneWidget, reason: reason);
            expect(
              find.text(pcStatsCpuTempUnavailableNote),
              findsOneWidget,
              reason: reason,
            );
            expect(
              find.textContaining('cpu_temp_unavailable'),
              findsNothing,
              reason: reason,
            );
            expect(
              find.textContaining('PawnIO'),
              findsNothing,
              reason: reason,
            );
            await tester.pumpWidget(const SizedBox());
          }
        }
      },
    );

    testWidgets('fits 2x2 with enlarged text and an error banner', (
      tester,
    ) async {
      final cache = PcStatsCache();
      final now = DateTime.utc(2026, 12, 19, 12);
      var fail = false;
      await tester.pumpWidget(
        _host(
          PcStatsTile(
            w: _ctx({'address': 'https://192.168.1.213:8765'}),
            cache: cache,
            clock: () => now,
            fetcher: (_) async {
              if (fail) throw const PcStatsTlsException();
              return PcStatsSnapshot.parse(_longNamesStatsBody);
            },
          ),
          size: const Size(220, 190),
          textScale: 2.0,
        ),
      );
      await _pumpFetch(tester);
      fail = true;
      await tester.pump(const Duration(seconds: 2));
      await _pumpFetch(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(pcStatsErrorKey), findsOneWidget);
      expect(find.text(pcStatsTlsErrorMessage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'fits error, verify action and cpu temp note at enlarged text',
      (tester) async {
        final cache = PcStatsCache();
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({'address': 'https://192.168.1.213:8765'}),
              cache: cache,
              fetcher: (_) async => throw const PcStatsTlsException(),
              healthFetcher: (_) async =>
                  const PcStatsHealth(status: 'ok', version: '1.0.0'),
            ),
            size: const Size(220, 190),
            textScale: 2.0,
          ),
        );
        await _pumpFetch(tester);
        expect(tester.takeException(), isNull);
        expect(find.text(pcStatsTlsErrorMessage), findsOneWidget);
        expect(find.byKey(pcStatsVerifyKey), findsOneWidget);
        await tester.tap(find.byKey(pcStatsVerifyKey));
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byKey(pcStatsVerifyResultKey), findsOneWidget);
        await tester.pumpWidget(const SizedBox());

        final dest = Uri.parse('https://192.168.1.214:8765');
        final t0 = DateTime.utc(2026, 12, 19, 12);
        cache.write(dest, PcStatsSnapshot.parse(_missingCpuTempBody), at: t0);
        await tester.pumpWidget(
          _host(
            PcStatsTile(
              w: _ctx({'address': dest.toString()}),
              cache: cache,
              clock: () => t0.add(const Duration(seconds: 1)),
              fetcher: (_) async => throw const PcStatsUnreachableException(),
            ),
            size: const Size(220, 190),
            textScale: 2.0,
          ),
        );
        await _pumpFetch(tester);
        expect(tester.takeException(), isNull);
        expect(find.text(pcStatsCpuTempUnavailableNote), findsOneWidget);
        expect(find.text(pcStatsUnreachableMessage), findsOneWidget);
        expect(find.text(pcStatsMissingAddressMessage), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
