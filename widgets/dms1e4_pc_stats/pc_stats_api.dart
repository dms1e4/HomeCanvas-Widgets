/// Pure Dart parser for the PFMonitor JSON schema 1 contract (see
/// `docs/api.md`).
///
/// Contains no HTTP, Flutter, Dio or HomeCanvas imports: it only parses and
/// validates `/v1/health` and `/v1/stats` JSON bodies. The HTTP client (Dio,
/// 2/4 s timeouts, redirects disabled), TLS leaf-certificate pinning and
/// optional Bearer token are implemented in `dms1e4_pc_stats.dart`.
library;

import 'dart:convert';

/// Contract schema version supported by this client.
const int pcStatsSchema = 1;

const String pcStatsIssueCpuUsageUnavailable = 'cpu_usage_unavailable';
const String pcStatsIssueCpuTempUnavailable = 'cpu_temp_unavailable';
const String pcStatsIssueGpuUsageUnavailable = 'gpu_usage_unavailable';
const String pcStatsIssueGpuTempUnavailable = 'gpu_temp_unavailable';

/// Documented `issues` codes. Unknown codes are tolerated.
const List<String> pcStatsKnownIssues = <String>[
  pcStatsIssueCpuUsageUnavailable,
  pcStatsIssueCpuTempUnavailable,
  pcStatsIssueGpuUsageUnavailable,
  pcStatsIssueGpuTempUnavailable,
];

const double pcStatsMinUsage = 0;
const double pcStatsMaxUsage = 100;
const double pcStatsMinTemp = -50;
const double pcStatsMaxTemp = 200;
const int pcStatsMaxHostLength = 255;

final RegExp _utcTimePattern = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})Z$',
);

/// Invalid response: malformed JSON, missing fields, wrong types or values.
class PcStatsFormatException implements FormatException {
  PcStatsFormatException(this.message, [this.source, this.offset]);

  @override
  final String message;

  @override
  final Object? source;

  @override
  final int? offset;

  @override
  String toString() => 'PcStatsFormatException: $message';
}

/// The `schema` field is an integer other than the supported one (1).
class PcStatsUnsupportedSchemaException implements Exception {
  const PcStatsUnsupportedSchemaException(this.schema);

  final Object? schema;

  @override
  String toString() =>
      'PcStatsUnsupportedSchemaException: unsupported schema $schema (supported: $pcStatsSchema)';
}

/// Response of `GET /v1/health` (host status and version, no hardware or
/// network data).
class PcStatsHealth {
  const PcStatsHealth({required this.status, required this.version});

  final String status;
  final String version;

  bool get isOk => status == 'ok';

  /// Parses the `GET /v1/health` body according to `docs/api.md`.
  ///
  /// Throws [PcStatsFormatException] if the JSON or fields are invalid.
  static PcStatsHealth parse(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (e) {
      throw PcStatsFormatException('Body is not valid JSON: ${e.message}');
    }
    if (decoded is! Map<String, dynamic>) {
      throw PcStatsFormatException('The root must be a JSON object.');
    }
    final status = decoded['status'];
    if (status is! String || status != 'ok') {
      throw PcStatsFormatException("'status' must be 'ok'.");
    }
    final version = decoded['version'];
    if (version is! String || version.trim().isEmpty || version.length > 64) {
      throw PcStatsFormatException(
        "'version' must be a non-empty string (max 64 characters).",
      );
    }
    return PcStatsHealth(status: status, version: version.trim());
  }
}

class PcCpuStats {
  const PcCpuStats({
    required this.name,
    required this.usage,
    required this.temp,
  });

  final String? name;
  final double? usage;
  final double? temp;
}

class PcGpuStats {
  const PcGpuStats({
    required this.name,
    required this.usage,
    required this.temp,
    required this.tempKind,
  });

  final String? name;
  final double? usage;
  final double? temp;

  /// `core`, `hotspot` or `null` (when `temp` is `null`).
  final String? tempKind;
}

class PcStatsSnapshot {
  const PcStatsSnapshot({
    required this.schema,
    required this.host,
    required this.time,
    required this.cpu,
    required this.gpu,
    required this.issues,
  });

  final int schema;
  final String host;

  /// Sampling instant, in UTC.
  final DateTime time;
  final PcCpuStats cpu;
  final PcGpuStats gpu;
  final List<String> issues;

  bool hasIssue(String code) => issues.contains(code);

  /// True when CPU temperature is missing (e.g. `cpu_temp_unavailable`).
  bool get cpuTempAvailable => cpu.temp != null;

  /// Parses the `GET /v1/stats` body according to `docs/api.md`.
  ///
  /// Throws [PcStatsUnsupportedSchemaException] if `schema` is an integer
  /// other than 1, [PcStatsFormatException] for any other non-conformity.
  static PcStatsSnapshot parse(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (e) {
      throw PcStatsFormatException('Body is not valid JSON: ${e.message}');
    }
    if (decoded is! Map<String, dynamic>) {
      throw PcStatsFormatException('The root must be a JSON object.');
    }
    final root = decoded;

    final schema = root['schema'];
    if (schema is! int) {
      throw PcStatsFormatException("'schema' must be an integer.");
    }
    if (schema != pcStatsSchema) {
      throw PcStatsUnsupportedSchemaException(schema);
    }

    final hostValue = _require(root, 'host', 'host');
    if (hostValue is! String ||
        hostValue.trim().isEmpty ||
        hostValue.length > pcStatsMaxHostLength) {
      throw PcStatsFormatException(
        "'host' must be a non-empty string (max $pcStatsMaxHostLength characters).",
      );
    }

    final timeValue = _require(root, 'time', 'time');
    if (timeValue is! String) {
      throw PcStatsFormatException("'time' must be a string.");
    }
    final time = _parseUtcTime(timeValue);

    final cpuValue = _require(root, 'cpu', 'cpu');
    if (cpuValue is! Map<String, dynamic>) {
      throw PcStatsFormatException("'cpu' must be an object.");
    }
    final cpu = PcCpuStats(
      name: _readNullableString(cpuValue, 'name', 'cpu.name'),
      usage: _readUsage(cpuValue, 'usage', 'cpu.usage'),
      temp: _readTemp(cpuValue, 'temp', 'cpu.temp'),
    );

    final gpuValue = _require(root, 'gpu', 'gpu');
    if (gpuValue is! Map<String, dynamic>) {
      throw PcStatsFormatException("'gpu' must be an object.");
    }
    final gpuTemp = _readTemp(gpuValue, 'temp', 'gpu.temp');
    var gpuTempKind = _readTempKind(gpuValue);
    if (gpuTemp == null) {
      gpuTempKind = null; // normalized: no temperature, no kind
    } else if (gpuTempKind == null) {
      throw PcStatsFormatException(
        "'gpu.tempKind' must be 'core' or 'hotspot' when 'gpu.temp' is present.",
      );
    }
    final gpu = PcGpuStats(
      name: _readNullableString(gpuValue, 'name', 'gpu.name'),
      usage: _readUsage(gpuValue, 'usage', 'gpu.usage'),
      temp: gpuTemp,
      tempKind: gpuTempKind,
    );

    final issues = _readIssues(root);

    return PcStatsSnapshot(
      schema: schema,
      host: hostValue,
      time: time,
      cpu: cpu,
      gpu: gpu,
      issues: issues,
    );
  }
}

DateTime _parseUtcTime(String value) {
  final match = _utcTimePattern.firstMatch(value);
  if (match == null) {
    throw PcStatsFormatException(
      "'time' must be UTC in the format YYYY-MM-DDTHH:MM:SSZ.",
    );
  }
  int part(int group) => int.parse(match.group(group)!);
  final year = part(1),
      month = part(2),
      day = part(3),
      hour = part(4),
      minute = part(5),
      second = part(6);
  final parsed = DateTime.utc(year, month, day, hour, minute, second);
  if (parsed.year != year ||
      parsed.month != month ||
      parsed.day != day ||
      parsed.hour != hour ||
      parsed.minute != minute ||
      parsed.second != second) {
    throw PcStatsFormatException("'time' is not a valid UTC date.");
  }
  return parsed;
}

Object? _require(Map<String, dynamic> parent, String key, String what) {
  if (!parent.containsKey(key)) {
    throw PcStatsFormatException("Missing required property: '$what'.");
  }
  return parent[key];
}

String? _readNullableString(
  Map<String, dynamic> parent,
  String key,
  String what,
) {
  final value = _require(parent, key, what);
  if (value == null || value is String) return value as String?;
  throw PcStatsFormatException("'$what' must be a string or null.");
}

double? _readNullableNumber(
  Map<String, dynamic> parent,
  String key,
  String what,
) {
  final value = _require(parent, key, what);
  if (value == null) return null;
  if (value is! num) {
    throw PcStatsFormatException("'$what' must be a number or null.");
  }
  final number = value.toDouble();
  if (!number.isFinite) {
    throw PcStatsFormatException("'$what' must be a finite number.");
  }
  return number;
}

double? _readUsage(Map<String, dynamic> parent, String key, String what) {
  final value = _readNullableNumber(parent, key, what);
  if (value != null && (value < pcStatsMinUsage || value > pcStatsMaxUsage)) {
    throw PcStatsFormatException(
      "'$what' must be in the range [$pcStatsMinUsage, $pcStatsMaxUsage].",
    );
  }
  return value;
}

double? _readTemp(Map<String, dynamic> parent, String key, String what) {
  final value = _readNullableNumber(parent, key, what);
  if (value != null && (value < pcStatsMinTemp || value > pcStatsMaxTemp)) {
    throw PcStatsFormatException(
      "'$what' must be in the range [$pcStatsMinTemp, $pcStatsMaxTemp].",
    );
  }
  return value;
}

String? _readTempKind(Map<String, dynamic> gpu) {
  final value = _require(gpu, 'tempKind', 'gpu.tempKind');
  if (value == null) return null;
  if (value == 'core' || value == 'hotspot') return value as String;
  throw PcStatsFormatException(
    "'gpu.tempKind' must be 'core', 'hotspot' or null.",
  );
}

List<String> _readIssues(Map<String, dynamic> root) {
  if (!root.containsKey('issues')) return const <String>[];
  final value = root['issues'];
  if (value is! List) {
    throw PcStatsFormatException("'issues' must be an array of strings.");
  }
  final result = <String>[];
  for (final item in value) {
    if (item is! String) {
      throw PcStatsFormatException("'issues' must contain only strings.");
    }
    result.add(item);
  }
  return List<String>.unmodifiable(result);
}
