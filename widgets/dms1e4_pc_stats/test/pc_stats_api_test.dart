import 'package:flutter_test/flutter_test.dart';

import 'package:home_canvas/dashboard/widgets/custom/addons/dms1e4_pc_stats/pc_stats_api.dart';

const String _completeJson = '''
{
  "schema": 1,
  "host": "DESKTOP-PC",
  "time": "2026-12-16T22:30:00Z",
  "cpu": { "name": "AMD Ryzen 7 5800X", "usage": 12.4, "temp": 54.0 },
  "gpu": { "name": "NVIDIA GeForce RTX 4070", "usage": 33.0, "temp": 61.0, "tempKind": "core" },
  "issues": []
}
''';

/// Builds a stats body; string arguments are raw JSON fragments (e.g. `'"PC"'`).
String _stats({
  Object? schema = 1,
  Object? host = '"PC"',
  Object? time = '"2026-12-16T22:30:00Z"',
  Object? cpuName = '"CPU"',
  Object? cpuUsage = 1,
  Object? cpuTemp = 40,
  Object? gpuName = '"GPU"',
  Object? gpuUsage = 2,
  Object? gpuTemp = 50,
  Object? tempKind = '"core"',
  Object? issues = '[]',
}) =>
    '''
{
  "schema": $schema,
  "host": $host,
  "time": $time,
  "cpu": { "name": $cpuName, "usage": $cpuUsage, "temp": $cpuTemp },
  "gpu": { "name": $gpuName, "usage": $gpuUsage, "temp": $gpuTemp, "tempKind": $tempKind },
  "issues": $issues
}
''';

void main() {
  group('PcStatsHealth.parse', () {
    test('parses ok status and version', () {
      final health = PcStatsHealth.parse('{"status":"ok","version":"1.2.3"}');
      expect(health.isOk, isTrue);
      expect(health.status, 'ok');
      expect(health.version, '1.2.3');
      expect(
        PcStatsHealth.parse('{"status":"ok","version":"0.1.0-fake"}').version,
        '0.1.0-fake',
      );
    });

    test('rejects malformed or non-ok health bodies', () {
      for (final body in <String>[
        '',
        'not json',
        '[]',
        '{}',
        '{"status":"starting","version":"1.0.0"}',
        '{"status":"ok"}',
        '{"status":"ok","version":""}',
        '{"status":"ok","version":1}',
        '{"status":"ok","version":"${'x' * 65}"}',
      ]) {
        expect(
          () => PcStatsHealth.parse(body),
          throwsA(isA<PcStatsFormatException>()),
          reason: body,
        );
      }
    });
  });

  group('PcStatsSnapshot.parse', () {
    test('parses a complete schema 1 response', () {
      final s = PcStatsSnapshot.parse(_completeJson);

      expect(s.schema, 1);
      expect(s.host, 'DESKTOP-PC');
      expect(s.time, DateTime.utc(2026, 12, 16, 22, 30, 0));
      expect(s.time.isUtc, isTrue);
      expect(s.cpu.name, 'AMD Ryzen 7 5800X');
      expect(s.cpu.usage, 12.4);
      expect(s.cpu.temp, 54.0);
      expect(s.gpu.name, 'NVIDIA GeForce RTX 4070');
      expect(s.gpu.usage, 33.0);
      expect(s.gpu.temp, 61.0);
      expect(s.gpu.tempKind, 'core');
      expect(s.issues, isEmpty);
      expect(s.hasIssue(pcStatsIssueCpuTempUnavailable), isFalse);
      expect(s.cpuTempAvailable, isTrue);
    });

    test(
      'parses the low-privilege host response with missing CPU temperature',
      () {
        const body = '''
      {
        "schema": 1,
        "host": "SIMONE",
        "time": "2026-12-18T17:21:22Z",
        "cpu": { "name": "11th Gen Intel(R) Core(TM) i5-11400F @ 2.60GHz", "usage": 3.5, "temp": null },
        "gpu": { "name": "AMD Radeon RX 7600", "usage": 1.0, "temp": 35.0, "tempKind": "core" },
        "issues": ["cpu_temp_unavailable"]
      }
      ''';

        final s = PcStatsSnapshot.parse(body);

        expect(s.cpu.temp, isNull);
        expect(s.cpuTempAvailable, isFalse);
        expect(s.cpu.usage, 3.5);
        expect(s.gpu.temp, 35.0);
        expect(s.gpu.tempKind, 'core');
        expect(s.hasIssue(pcStatsIssueCpuTempUnavailable), isTrue);
        expect(s.issues, ['cpu_temp_unavailable']);
      },
    );

    test('parses all null metrics with all documented issue codes', () {
      final s = PcStatsSnapshot.parse(
        _stats(
          cpuName: null,
          cpuUsage: null,
          cpuTemp: null,
          gpuName: null,
          gpuUsage: null,
          gpuTemp: null,
          tempKind: null,
          issues: '["cpu_usage_unavailable", "cpu_temp_unavailable", "gpu_usage_unavailable", "gpu_temp_unavailable"]',
        ),
      );

      expect(s.cpu.name, isNull);
      expect(s.cpu.usage, isNull);
      expect(s.cpu.temp, isNull);
      expect(s.gpu.name, isNull);
      expect(s.gpu.usage, isNull);
      expect(s.gpu.temp, isNull);
      expect(s.gpu.tempKind, isNull);
      for (final code in pcStatsKnownIssues) {
        expect(s.hasIssue(code), isTrue, reason: code);
      }
    });

    test('accepts hotspot temperature and boundary numeric values', () {
      final s = PcStatsSnapshot.parse(
        _stats(
          cpuUsage: 0,
          cpuTemp: -50,
          gpuUsage: 100,
          gpuTemp: 200,
          tempKind: '"hotspot"',
        ),
      );

      expect(s.cpu.usage, 0);
      expect(s.cpu.temp, -50);
      expect(s.gpu.usage, 100);
      expect(s.gpu.temp, 200);
      expect(s.gpu.tempKind, 'hotspot');
    });

    test(
      'missing issues defaults to empty and unknown issue codes are kept',
      () {
        const withoutIssues = '''
      {"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z",
       "cpu":{"name":"CPU","usage":1,"temp":2},
       "gpu":{"name":"GPU","usage":3,"temp":4,"tempKind":"core"}}
      ''';
        expect(PcStatsSnapshot.parse(withoutIssues).issues, isEmpty);

        final unknown = PcStatsSnapshot.parse(
          _stats(issues: '["future_code"]'),
        );
        expect(unknown.issues, ['future_code']);
        expect(unknown.hasIssue(pcStatsIssueCpuTempUnavailable), isFalse);
      },
    );

    test('ignores unknown extra properties', () {
      const body = '''
      {"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z","future":true,
       "cpu":{"name":"CPU","usage":1,"temp":2,"extra":1},
       "gpu":{"name":"GPU","usage":3,"temp":4,"tempKind":"core","extra":2},
       "issues":[]}
      ''';
      expect(PcStatsSnapshot.parse(body).host, 'PC');
    });

    test('null gpu.temp normalizes tempKind to null', () {
      final s = PcStatsSnapshot.parse(
        _stats(gpuTemp: null, tempKind: '"core"', gpuUsage: null),
      );
      expect(s.gpu.temp, isNull);
      expect(s.gpu.tempKind, isNull);
    });

    test('present gpu.temp requires tempKind', () {
      expect(
        () => PcStatsSnapshot.parse(_stats(gpuTemp: 40, tempKind: null)),
        throwsA(isA<PcStatsFormatException>()),
      );
    });

    test('unsupported schema is reported separately', () {
      expect(
        () => PcStatsSnapshot.parse(_stats(schema: 2)),
        throwsA(
          isA<PcStatsUnsupportedSchemaException>().having(
            (e) => e.schema,
            'schema',
            2,
          ),
        ),
      );
      expect(
        () => PcStatsSnapshot.parse(_stats(schema: 0)),
        throwsA(
          isA<PcStatsUnsupportedSchemaException>().having(
            (e) => e.schema,
            'schema',
            0,
          ),
        ),
      );
      expect(
        () => PcStatsSnapshot.parse(_stats(schema: 2)),
        isNot(throwsA(isA<PcStatsFormatException>())),
      );
    });

    test('malformed bodies are rejected', () {
      for (final body in <String>[
        'not json',
        '',
        '[]',
        'null',
        '{"schema":1}',
        _stats(schema: '"1"'),
        _stats(schema: '1.5'),
        _stats(schema: 'true'),
        _stats(schema: null),
      ]) {
        expect(
          () => PcStatsSnapshot.parse(body),
          throwsA(isA<PcStatsFormatException>()),
          reason: body,
        );
      }
    });

    test('missing required properties are rejected', () {
      const bodies = <String>[
        // host, time, cpu, gpu and nested fields missing one at a time.
        '{"schema":1,"time":"2026-12-16T22:30:00Z","cpu":{"name":null,"usage":null,"temp":null},"gpu":{"name":null,"usage":null,"temp":null,"tempKind":null}}',
        '{"schema":1,"host":"PC","cpu":{"name":null,"usage":null,"temp":null},"gpu":{"name":null,"usage":null,"temp":null,"tempKind":null}}',
        '{"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z","gpu":{"name":null,"usage":null,"temp":null,"tempKind":null}}',
        '{"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z","cpu":{"name":null,"usage":null,"temp":null}}',
        '{"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z","cpu":{"usage":null,"temp":null},"gpu":{"name":null,"usage":null,"temp":null,"tempKind":null}}',
        '{"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z","cpu":{"name":null,"temp":null},"gpu":{"name":null,"usage":null,"temp":null,"tempKind":null}}',
        '{"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z","cpu":{"name":null,"usage":null},"gpu":{"name":null,"usage":null,"temp":null,"tempKind":null}}',
        '{"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z","cpu":{"name":null,"usage":null,"temp":null},"gpu":{"usage":null,"temp":null,"tempKind":null}}',
        '{"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z","cpu":{"name":null,"usage":null,"temp":null},"gpu":{"name":null,"temp":null,"tempKind":null}}',
        '{"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z","cpu":{"name":null,"usage":null,"temp":null},"gpu":{"name":null,"usage":null,"tempKind":null}}',
        '{"schema":1,"host":"PC","time":"2026-12-16T22:30:00Z","cpu":{"name":null,"usage":null,"temp":null},"gpu":{"name":null,"usage":null,"temp":null}}',
      ];
      for (final body in bodies) {
        expect(
          () => PcStatsSnapshot.parse(body),
          throwsA(isA<PcStatsFormatException>()),
          reason: body,
        );
      }
    });

    test('wrong types are rejected', () {
      for (final body in <String>[
        _stats(host: '123'),
        _stats(host: '""'),
        _stats(host: '"   "'),
        _stats(time: '20261216'),
        _stats(cpuName: '5'),
        _stats(cpuUsage: '"1"'),
        _stats(cpuTemp: 'false'),
        _stats(gpuName: '[]'),
        _stats(gpuUsage: '{}'),
        _stats(gpuTemp: '"hot"'),
        _stats(tempKind: '"junction"'),
        _stats(issues: '"none"'),
        _stats(issues: '[1]'),
        _stats(issues: 'null'),
      ]) {
        expect(
          () => PcStatsSnapshot.parse(body),
          throwsA(isA<PcStatsFormatException>()),
          reason: body,
        );
      }
    });

    test('usage and temperature ranges are validated', () {
      for (final body in <String>[
        _stats(cpuUsage: -0.1),
        _stats(cpuUsage: 100.1),
        _stats(cpuUsage: 250),
        _stats(gpuUsage: -1),
        _stats(gpuUsage: 101),
        _stats(cpuTemp: -50.1),
        _stats(cpuTemp: 200.1),
        _stats(cpuTemp: 999),
        _stats(gpuTemp: -60),
        _stats(gpuTemp: 201),
      ]) {
        expect(
          () => PcStatsSnapshot.parse(body),
          throwsA(isA<PcStatsFormatException>()),
          reason: body,
        );
      }
    });

    test('invalid UTC time formats are rejected', () {
      for (final time in <String>[
        '"2026-12-16 22:30:00"',
        '"2026-12-16T22:30:00+01:00"',
        '"2026-12-16T22:30:00"',
        '"2026-13-40T22:30:00Z"',
        '"2026-02-30T22:30:00Z"',
        '"2026-12-16T24:00:00Z"',
        '"not-a-date"',
      ]) {
        expect(
          () => PcStatsSnapshot.parse(_stats(time: time)),
          throwsA(isA<PcStatsFormatException>()),
          reason: time,
        );
      }
    });

    test('host longer than 255 characters is rejected', () {
      final longHost = '"${'a' * 256}"';
      expect(
        () => PcStatsSnapshot.parse(_stats(host: longHost)),
        throwsA(isA<PcStatsFormatException>()),
      );
      final maxHost = '"${'a' * 255}"';
      expect(PcStatsSnapshot.parse(_stats(host: maxHost)).host.length, 255);
    });
  });
}
