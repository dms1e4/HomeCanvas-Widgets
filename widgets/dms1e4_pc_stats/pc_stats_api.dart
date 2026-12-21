/// Parser del contratto JSON schema 1 di PFMonitor (vedi `docs/api.md`).
///
/// File puro Dart, senza dipendenze da Flutter: è condiviso dal parser del
/// widget e dai test iniziali della Fase 1.
library;

import 'dart:convert';

/// Versione dello schema supportata da questo client.
const int pcStatsSchema = 1;

const String pcStatsIssueCpuUsageUnavailable = 'cpu_usage_unavailable';
const String pcStatsIssueCpuTempUnavailable = 'cpu_temp_unavailable';
const String pcStatsIssueGpuUsageUnavailable = 'gpu_usage_unavailable';
const String pcStatsIssueGpuTempUnavailable = 'gpu_temp_unavailable';

/// Codici documentati di `issues`. Codici sconosciuti sono tollerati.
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

/// Risposta non valida: JSON malformato, campi mancanti, tipi o valori errati.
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

/// Il campo `schema` è un intero diverso da quello supportato (1).
class PcStatsUnsupportedSchemaException implements Exception {
  const PcStatsUnsupportedSchemaException(this.schema);

  final Object? schema;

  @override
  String toString() =>
      'PcStatsUnsupportedSchemaException: schema $schema non supportato (supportato: $pcStatsSchema)';
}

/// Risposta di `GET /v1/health` (stato e versione dell'host, nessun dato
/// hardware o di rete).
class PcStatsHealth {
  const PcStatsHealth({required this.status, required this.version});

  final String status;
  final String version;

  bool get isOk => status == 'ok';

  /// Analizza il corpo di `GET /v1/health` secondo `docs/api.md`.
  ///
  /// Lancia [PcStatsFormatException] se il JSON o i campi non sono validi.
  static PcStatsHealth parse(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (e) {
      throw PcStatsFormatException('Body non è JSON valido: ${e.message}');
    }
    if (decoded is! Map<String, dynamic>) {
      throw PcStatsFormatException('La radice deve essere un oggetto JSON.');
    }
    final status = decoded['status'];
    if (status is! String || status != 'ok') {
      throw PcStatsFormatException("'status' deve essere 'ok'.");
    }
    final version = decoded['version'];
    if (version is! String || version.trim().isEmpty || version.length > 64) {
      throw PcStatsFormatException(
        "'version' deve essere una stringa non vuota (max 64 caratteri).",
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

  /// `core`, `hotspot` o `null` (quando `temp` è `null`).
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

  /// Istante del campionamento, in UTC.
  final DateTime time;
  final PcCpuStats cpu;
  final PcGpuStats gpu;
  final List<String> issues;

  bool hasIssue(String code) => issues.contains(code);

  /// Vero se la temperatura CPU manca (es. `cpu_temp_unavailable`).
  bool get cpuTempAvailable => cpu.temp != null;

  /// Analizza il corpo di `GET /v1/stats` secondo `docs/api.md`.
  ///
  /// Lancia [PcStatsUnsupportedSchemaException] se `schema` è un intero
  /// diverso da 1, [PcStatsFormatException] per ogni altra non conformità.
  static PcStatsSnapshot parse(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException catch (e) {
      throw PcStatsFormatException('Body non è JSON valido: ${e.message}');
    }
    if (decoded is! Map<String, dynamic>) {
      throw PcStatsFormatException('La radice deve essere un oggetto JSON.');
    }
    final root = decoded;

    final schema = root['schema'];
    if (schema is! int) {
      throw PcStatsFormatException("'schema' deve essere un intero.");
    }
    if (schema != pcStatsSchema) {
      throw PcStatsUnsupportedSchemaException(schema);
    }

    final hostValue = _require(root, 'host', 'host');
    if (hostValue is! String ||
        hostValue.trim().isEmpty ||
        hostValue.length > pcStatsMaxHostLength) {
      throw PcStatsFormatException(
        "'host' deve essere una stringa non vuota (max $pcStatsMaxHostLength caratteri).",
      );
    }

    final timeValue = _require(root, 'time', 'time');
    if (timeValue is! String) {
      throw PcStatsFormatException("'time' deve essere una stringa.");
    }
    final time = _parseUtcTime(timeValue);

    final cpuValue = _require(root, 'cpu', 'cpu');
    if (cpuValue is! Map<String, dynamic>) {
      throw PcStatsFormatException("'cpu' deve essere un oggetto.");
    }
    final cpu = PcCpuStats(
      name: _readNullableString(cpuValue, 'name', 'cpu.name'),
      usage: _readUsage(cpuValue, 'usage', 'cpu.usage'),
      temp: _readTemp(cpuValue, 'temp', 'cpu.temp'),
    );

    final gpuValue = _require(root, 'gpu', 'gpu');
    if (gpuValue is! Map<String, dynamic>) {
      throw PcStatsFormatException("'gpu' deve essere un oggetto.");
    }
    final gpuTemp = _readTemp(gpuValue, 'temp', 'gpu.temp');
    var gpuTempKind = _readTempKind(gpuValue);
    if (gpuTemp == null) {
      gpuTempKind = null; // normalizzato: nessuna temperatura, nessun tipo
    } else if (gpuTempKind == null) {
      throw PcStatsFormatException(
        "'gpu.tempKind' deve essere 'core' o 'hotspot' quando 'gpu.temp' è presente.",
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
      "'time' deve essere UTC nel formato YYYY-MM-DDTHH:MM:SSZ.",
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
    throw PcStatsFormatException("'time' non è una data UTC valida.");
  }
  return parsed;
}

Object? _require(Map<String, dynamic> parent, String key, String what) {
  if (!parent.containsKey(key)) {
    throw PcStatsFormatException("Proprietà obbligatoria mancante: '$what'.");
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
  throw PcStatsFormatException("'$what' deve essere una stringa o null.");
}

double? _readNullableNumber(
  Map<String, dynamic> parent,
  String key,
  String what,
) {
  final value = _require(parent, key, what);
  if (value == null) return null;
  if (value is! num) {
    throw PcStatsFormatException("'$what' deve essere un numero o null.");
  }
  final number = value.toDouble();
  if (!number.isFinite) {
    throw PcStatsFormatException("'$what' deve essere un numero finito.");
  }
  return number;
}

double? _readUsage(Map<String, dynamic> parent, String key, String what) {
  final value = _readNullableNumber(parent, key, what);
  if (value != null && (value < pcStatsMinUsage || value > pcStatsMaxUsage)) {
    throw PcStatsFormatException(
      "'$what' deve essere nell'intervallo [$pcStatsMinUsage, $pcStatsMaxUsage].",
    );
  }
  return value;
}

double? _readTemp(Map<String, dynamic> parent, String key, String what) {
  final value = _readNullableNumber(parent, key, what);
  if (value != null && (value < pcStatsMinTemp || value > pcStatsMaxTemp)) {
    throw PcStatsFormatException(
      "'$what' deve essere nell'intervallo [$pcStatsMinTemp, $pcStatsMaxTemp].",
    );
  }
  return value;
}

String? _readTempKind(Map<String, dynamic> gpu) {
  final value = _require(gpu, 'tempKind', 'gpu.tempKind');
  if (value == null) return null;
  if (value == 'core' || value == 'hotspot') return value as String;
  throw PcStatsFormatException(
    "'gpu.tempKind' deve essere 'core', 'hotspot' o null.",
  );
}

List<String> _readIssues(Map<String, dynamic> root) {
  if (!root.containsKey('issues')) return const <String>[];
  final value = root['issues'];
  if (value is! List) {
    throw PcStatsFormatException("'issues' deve essere un array di stringhe.");
  }
  final result = <String>[];
  for (final item in value) {
    if (item is! String) {
      throw PcStatsFormatException("'issues' deve contenere solo stringhe.");
    }
    result.add(item);
  }
  return List<String>.unmodifiable(result);
}
