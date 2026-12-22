// HomeCanvas widget "PC stats" (Phase 4, dms1e4/PFMonitor#21).
//
// Shows CPU and GPU usage and temperatures of a Windows PC read over HTTPS
// from the local host. Only HTTPS URLs with an explicit port and an RFC 1918
// private IPv4 address (10/8, 172.16/12, 192.168/16) are accepted; loopback,
// link-local, public and obfuscated addresses are rejected
// (dms1e4/PFMonitor#61).
//
// The tile owns one pinned HomeCanvas HTTP client (2/4 s timeouts, redirects
// disabled) for its lifetime, reuses it for polling and manual connection
// checks, recreates it only when the normalized address or fingerprint changes
// and closes it in dispose. Polls only while the tile is visible and keeps the
// last valid reading per address in memory (LRU cache, 16 destinations). The
// TLS handshake trusts only the PC's leaf certificate, pinned by its SHA-256
// fingerprint in the tile settings (dms1e4/PFMonitor#57).
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/material.dart';

import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/tile_bits.dart';
import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/services/http_client.dart';
import 'package:home_canvas/widgets/pause_when_hidden.dart';
import 'package:home_canvas/widgets/shown_timers.dart';

import 'pc_stats_api.dart';

const String pcStatsType = 'dms1e4_pc_stats';
const Duration pcStatsConnectTimeout = Duration(seconds: 2);
const Duration pcStatsReceiveTimeout = Duration(seconds: 4);

/// How long the last valid reading is considered fresh.
const Duration pcStatsCacheFreshFor = Duration(seconds: 30);

/// Maximum number of destinations kept in memory by the LRU cache.
const int pcStatsCacheCapacity = 16;

/// Limit of the text enlarged by the system/HomeCanvas inside the tile: past
/// this threshold the layout compacts the content instead of shrinking it or
/// letting it overflow the tile. The panel default is 1.0.
const double pcStatsMaxTextScale = 1.6;

String get pcStatsMissingAddressMessage => tr(
  'widget.dms1e4_pc_stats.missingAddress',
  'Open the tile\'s settings and enter the PC\'s HTTPS address '
      '(e.g. https://192.168.1.213:8765).',
);
String get pcStatsInvalidAddressMessage => tr(
  'widget.dms1e4_pc_stats.invalidAddress',
  'Invalid address: open the tile\'s settings and use HTTPS with a private '
      'IP address and port (e.g. https://192.168.1.213:8765).',
);
String get pcStatsMissingFingerprintMessage => tr(
  'widget.dms1e4_pc_stats.missingFingerprint',
  'Certificate fingerprint missing: copy the SHA-256 fingerprint shown by '
      'install.ps1 or the PFMonitor wizard into the tile\'s settings. See '
      'https://github.com/dms1e4/PFMonitor.',
);
String get pcStatsInvalidFingerprintMessage => tr(
  'widget.dms1e4_pc_stats.invalidFingerprint',
  'Invalid certificate fingerprint: enter the 64-character SHA-256 '
      'fingerprint shown by install.ps1 or the PFMonitor wizard in the tile\'s '
      'settings (colons and spaces are allowed). See '
      'https://github.com/dms1e4/PFMonitor.',
);
String get pcStatsLoadingMessage =>
    tr('widget.dms1e4_pc_stats.loading', 'First reading…');
String get pcStatsTlsErrorMessage => tr(
  'widget.dms1e4_pc_stats.tlsError',
  'The PC\'s certificate doesn\'t match the fingerprint in this tile\'s '
      'settings. Copy the SHA-256 fingerprint shown by install.ps1 or the '
      'PFMonitor wizard at https://github.com/dms1e4/PFMonitor.',
);
String get pcStatsUnauthorizedMessage => tr(
  'widget.dms1e4_pc_stats.unauthorized',
  'Wrong or missing token (401): enter it in the tile\'s settings or generate '
      'a new one with --rotate-token from the PFMonitor repository.',
);
String get pcStatsUnsupportedSchemaMessage => tr(
  'widget.dms1e4_pc_stats.unsupportedSchema',
  'Unsupported schema: update the host and widget from '
      'https://github.com/dms1e4/PFMonitor to the latest version.',
);
String get pcStatsInvalidResponseMessage => tr(
  'widget.dms1e4_pc_stats.invalidResponse',
  'Invalid response: check the host address and version from '
      'https://github.com/dms1e4/PFMonitor.',
);
String get pcStatsTimeoutMessage => tr(
  'widget.dms1e4_pc_stats.timeout',
  'Timed out: check that the PC is on and connected to the same network.',
);
String get pcStatsUnreachableMessage => tr(
  'widget.dms1e4_pc_stats.unreachable',
  'Host unreachable: check that the PC is on, the address and the firewall '
      'rule for the PFMonitor host at https://github.com/dms1e4/PFMonitor.',
);
String get pcStatsVerifyConnectionLabel =>
    tr('widget.dms1e4_pc_stats.checkConnection', 'Check connection');
String get pcStatsVerifyingMessage =>
    tr('widget.dms1e4_pc_stats.checkingConnection', 'Checking connection…');
String get pcStatsCpuTempUnavailableNote => tr(
  'widget.dms1e4_pc_stats.cpuTempUnavailableNote',
  'CPU temperature unavailable',
);
String get pcStatsCpuTempUnavailableTooltip => tr(
  'widget.dms1e4_pc_stats.cpuTempUnavailableTooltip',
  'CPU temperature is not available (cpu_temp_unavailable). The optional '
      'PawnIO driver or its access permissions (ACL) may not be set up. To '
      'enable it, install PawnIO separately with consent and check the ACL '
      'with install.ps1 -Verify. See https://github.com/dms1e4/PFMonitor.',
);

String pcStatsHttpErrorMessage(int? status) => tr(
  'widget.dms1e4_pc_stats.httpError',
  'Unexpected response (HTTP {status}): check the host address and version.',
  {'status': status ?? '?'},
);

String pcStatsConnectionOkMessage(PcStatsHealth health) => tr(
  'widget.dms1e4_pc_stats.connectionOk',
  'Connection OK · host {version}',
  {'version': health.version},
);

/// Key of the metrics block, for tests of stale-data dimming.
const Key pcStatsMetricsKey = Key('pc_stats_metrics');
const Key pcStatsErrorKey = Key('pc_stats_error');
const Key pcStatsNoticeKey = Key('pc_stats_notice');
const Key pcStatsVerifyKey = Key('pc_stats_verify');
const Key pcStatsVerifyResultKey = Key('pc_stats_verify_result');

/// Widget configuration problem (missing/invalid address or fingerprint).
enum PcStatsConfigurationProblem {
  addressMissing,
  addressInvalid,
  fingerprintMissing,
  fingerprintInvalid,
}

String _pcStatsConfigurationMessage(PcStatsConfigurationProblem problem) {
  switch (problem) {
    case PcStatsConfigurationProblem.addressMissing:
      return pcStatsMissingAddressMessage;
    case PcStatsConfigurationProblem.addressInvalid:
      return pcStatsInvalidAddressMessage;
    case PcStatsConfigurationProblem.fingerprintMissing:
      return pcStatsMissingFingerprintMessage;
    case PcStatsConfigurationProblem.fingerprintInvalid:
      return pcStatsInvalidFingerprintMessage;
  }
}

/// Widget configuration error (missing or invalid address or fingerprint).
class PcStatsConfigurationException implements Exception {
  const PcStatsConfigurationException(this.problem);
  const PcStatsConfigurationException.missing()
    : problem = PcStatsConfigurationProblem.addressMissing;
  const PcStatsConfigurationException.invalid()
    : problem = PcStatsConfigurationProblem.addressInvalid;
  const PcStatsConfigurationException.addressMissing()
    : problem = PcStatsConfigurationProblem.addressMissing;
  const PcStatsConfigurationException.addressInvalid()
    : problem = PcStatsConfigurationProblem.addressInvalid;
  const PcStatsConfigurationException.fingerprintMissing()
    : problem = PcStatsConfigurationProblem.fingerprintMissing;
  const PcStatsConfigurationException.fingerprintInvalid()
    : problem = PcStatsConfigurationProblem.fingerprintInvalid;

  final PcStatsConfigurationProblem problem;

  String get message => _pcStatsConfigurationMessage(problem);
  bool get missing =>
      problem == PcStatsConfigurationProblem.addressMissing ||
      problem == PcStatsConfigurationProblem.fingerprintMissing;

  @override
  String toString() => 'PcStatsConfigurationException: $message';
}

/// HTTP response with a status other than 200.
class PcStatsHttpException implements Exception {
  const PcStatsHttpException(this.statusCode);

  final int? statusCode;

  @override
  String toString() => 'PcStatsHttpException: HTTP $statusCode';
}

/// TLS error: the PC's certificate does not match the pinned fingerprint or the
/// handshake failed.
class PcStatsTlsException implements Exception {
  const PcStatsTlsException();

  @override
  String toString() => 'TLS error';
}

/// Connection or response timeout.
class PcStatsTimeoutException implements Exception {
  const PcStatsTimeoutException();

  @override
  String toString() => 'Timed out';
}

/// PC off, no network or connection refused.
class PcStatsUnreachableException implements Exception {
  const PcStatsUnreachableException();

  @override
  String toString() => 'Host unreachable';
}

/// Last valid reading kept for a destination.
class PcStatsCacheEntry {
  const PcStatsCacheEntry({required this.snapshot, required this.fetchedAt});

  final PcStatsSnapshot snapshot;
  final DateTime fetchedAt;

  Duration age(DateTime now) {
    final elapsed = now.difference(fetchedAt);
    return elapsed.isNegative ? Duration.zero : elapsed;
  }

  bool isFresh(DateTime now) => age(now) <= pcStatsCacheFreshFor;
}

/// In-memory cache of the last valid responses, with an LRU limit.
///
/// The key is the normalized destination alone (scheme, private IP and port):
/// the token is never stored or used as a key. An error does not write to the
/// cache, so the last valid reading remains available.
class PcStatsCache {
  PcStatsCache({
    this.capacity = pcStatsCacheCapacity,
    DateTime Function()? clock,
  }) : assert(capacity > 0),
       _clock = clock ?? DateTime.now;

  final int capacity;
  final DateTime Function() _clock;
  final LinkedHashMap<String, PcStatsCacheEntry> _entries =
      LinkedHashMap<String, PcStatsCacheEntry>();

  int get length => _entries.length;

  List<String> get keys => List<String>.unmodifiable(_entries.keys);

  static String _key(Uri destination) =>
      destination.replace(path: '', query: null, fragment: null).toString();

  /// Reads the entry and makes it the most recent one (LRU access).
  PcStatsCacheEntry? read(Uri destination) {
    final key = _key(destination);
    final entry = _entries.remove(key);
    if (entry == null) return null;
    _entries[key] = entry;
    return entry;
  }

  /// Looks up the entry without changing the LRU order.
  PcStatsCacheEntry? peek(Uri destination) => _entries[_key(destination)];

  /// Stores the last valid reading, making it the most recent entry.
  void write(Uri destination, PcStatsSnapshot snapshot, {DateTime? at}) {
    final key = _key(destination);
    _entries.remove(key);
    _entries[key] = PcStatsCacheEntry(
      snapshot: snapshot,
      fetchedAt: at ?? _clock(),
    );
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
  }

  void clear() => _entries.clear();
}

/// Cache shared between tiles on the panel.
final PcStatsCache pcStatsCache = PcStatsCache();

/// Classified outcome of an error shown by the widget.
enum PcStatsErrorKind {
  configurationMissing,
  configurationInvalid,
  fingerprintMissing,
  fingerprintInvalid,
  tls,
  unauthorized,
  http,
  unsupportedSchema,
  invalidResponse,
  timeout,
  unreachable,
}

class PcStatsError {
  const PcStatsError(this.kind, this.message);

  final PcStatsErrorKind kind;
  final String message;

  @override
  String toString() => 'PcStatsError(${kind.name}): $message';
}

/// Classifies a fetch/parsing error into a distinct widget state.
PcStatsError pcStatsErrorFor(Object error) {
  if (error is PcStatsConfigurationException) {
    final kind = switch (error.problem) {
      PcStatsConfigurationProblem.addressMissing =>
        PcStatsErrorKind.configurationMissing,
      PcStatsConfigurationProblem.addressInvalid =>
        PcStatsErrorKind.configurationInvalid,
      PcStatsConfigurationProblem.fingerprintMissing =>
        PcStatsErrorKind.fingerprintMissing,
      PcStatsConfigurationProblem.fingerprintInvalid =>
        PcStatsErrorKind.fingerprintInvalid,
    };
    return PcStatsError(kind, error.message);
  }
  if (error is PcStatsTlsException) {
    return PcStatsError(PcStatsErrorKind.tls, pcStatsTlsErrorMessage);
  }
  if (error is PcStatsTimeoutException) {
    return PcStatsError(PcStatsErrorKind.timeout, pcStatsTimeoutMessage);
  }
  if (error is PcStatsUnreachableException) {
    return PcStatsError(
      PcStatsErrorKind.unreachable,
      pcStatsUnreachableMessage,
    );
  }
  if (error is PcStatsHttpException) {
    if (error.statusCode == 401) {
      return PcStatsError(
        PcStatsErrorKind.unauthorized,
        pcStatsUnauthorizedMessage,
      );
    }
    return PcStatsError(
      PcStatsErrorKind.http,
      pcStatsHttpErrorMessage(error.statusCode),
    );
  }
  if (error is PcStatsUnsupportedSchemaException) {
    return PcStatsError(
      PcStatsErrorKind.unsupportedSchema,
      pcStatsUnsupportedSchemaMessage,
    );
  }
  if (error is PcStatsFormatException) {
    return PcStatsError(
      PcStatsErrorKind.invalidResponse,
      pcStatsInvalidResponseMessage,
    );
  }
  if (error is DioException) {
    final status = error.response?.statusCode;
    if (status != null) return pcStatsErrorFor(PcStatsHttpException(status));
    if (error.type == DioExceptionType.badCertificate ||
        _isTlsFailure(error.error)) {
      return PcStatsError(PcStatsErrorKind.tls, pcStatsTlsErrorMessage);
    }
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.sendTimeout) {
      return PcStatsError(PcStatsErrorKind.timeout, pcStatsTimeoutMessage);
    }
    return PcStatsError(
      PcStatsErrorKind.unreachable,
      pcStatsUnreachableMessage,
    );
  }
  return PcStatsError(PcStatsErrorKind.unreachable, pcStatsUnreachableMessage);
}

bool _isPrivateIpv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return false;
  final octets = <int>[];
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return false;
    for (final unit in part.codeUnits) {
      if (unit < 0x30 || unit > 0x39) return false;
    }
    if (part.length > 1 && part.startsWith('0')) return false;
    final value = int.parse(part);
    if (value > 255) return false;
    octets.add(value);
  }
  final first = octets[0];
  final second = octets[1];
  // RFC 1918 private ranges only: 10.0.0.0/8, 172.16.0.0/12 and
  // 192.168.0.0/16. Loopback (127.0.0.0/8), link-local (169.254.0.0/16),
  // public addresses and IPv6/IPv4-mapped forms are rejected even outside
  // tests (dms1e4/PFMonitor#61).
  return first == 10 ||
      (first == 172 && second >= 16 && second <= 31) ||
      (first == 192 && second == 168);
}

/// Validates and normalizes the PC certificate SHA-256 fingerprint.
///
/// Accepts upper or lower case and optional ':' or whitespace separators;
/// returns 64 lowercase hexadecimal characters, or `null` if invalid.
String? normalizePcStatsFingerprint(String raw) {
  final compact = raw.replaceAll(RegExp(r'[\s:]'), '');
  if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(compact)) return null;
  return compact.toLowerCase();
}

/// Alias for [normalizePcStatsFingerprint] matching the address parser naming.
String? parsePcStatsFingerprint(String raw) => normalizePcStatsFingerprint(raw);

/// Validates and normalizes the host's HTTPS address.
///
/// Accepts only HTTPS, an RFC 1918 private IPv4 address (10.0.0.0/8,
/// 172.16.0.0/12 or 192.168.0.0/16), an explicit valid port and no
/// credentials, query, fragment or path. Loopback (127.0.0.0/8), link-local,
/// public, hostname, IPv6/IPv4-mapped and obfuscated forms are rejected.
/// Returns `null` if it is missing or invalid.
Uri? parsePcStatsAddress(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
  if (!uri.hasAuthority ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  if (uri.path.isNotEmpty && uri.path != '/') return null;
  // Dart removes a default scheme port (:443) from Uri, so check the raw
  // authority to require an explicitly written port.
  final schemeEnd = trimmed.indexOf('://');
  if (schemeEnd < 0) return null;
  final afterScheme = trimmed.substring(schemeEnd + 3);
  var authorityEnd = afterScheme.length;
  for (final separator in const <String>['/', '?', '#']) {
    final index = afterScheme.indexOf(separator);
    if (index >= 0 && index < authorityEnd) authorityEnd = index;
  }
  final authority = afterScheme.substring(0, authorityEnd);
  if (!RegExp(r'^[^:@/?#]+:\d+$').hasMatch(authority)) return null;
  final port = uri.port;
  if (port < 1 || port > 65535) return null;
  if (!_isPrivateIpv4(uri.host)) return null;
  return uri.replace(path: '', query: null, fragment: null);
}

/// Widget HTTPS client: uses the HomeCanvas client timeouts/redirects and pins
/// the PC's leaf certificate SHA-256 fingerprint during the TLS handshake.
///
/// The callback runs in the handshake, before any HTTP request (and bearer
/// token) is sent, and accepts only the configured host and port with a leaf
/// certificate whose DER SHA-256 matches [pin]. Only the pinned leaf
/// certificate is accepted; there is no fallback.
Dio pcStatsHttpClient(Uri base, String pin) {
  final dio = httpClient(
    connect: pcStatsConnectTimeout,
    receive: pcStatsReceiveTimeout,
    followRedirects: false,
  );
  dio.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () =>
        HttpClient(context: SecurityContext(withTrustedRoots: false))
          ..badCertificateCallback = (cert, host, port) =>
              host == base.host &&
              port == base.port &&
              sha256.convert(cert.der).toString() == pin,
  );
  return dio;
}

/// Client with a custom adapter, for HTTP-level tests.
@visibleForTesting
Dio pcStatsDioWithAdapter(HttpClientAdapter adapter) =>
    Dio(BaseOptions(followRedirects: false))..httpClientAdapter = adapter;

Never _throwMappedDio(DioException error) {
  final status = error.response?.statusCode;
  if (status != null) throw PcStatsHttpException(status);
  if (error.type == DioExceptionType.badCertificate ||
      _isTlsFailure(error.error)) {
    throw const PcStatsTlsException();
  }
  if (error.type == DioExceptionType.connectionTimeout ||
      error.type == DioExceptionType.receiveTimeout ||
      error.type == DioExceptionType.sendTimeout) {
    throw const PcStatsTimeoutException();
  }
  throw const PcStatsUnreachableException();
}

bool _isTlsFailure(Object? error) {
  if (error == null) return false;
  if (error is HandshakeException ||
      error is TlsException ||
      error is CertificateException) {
    return true;
  }
  if (error is DioException) {
    return error.type == DioExceptionType.badCertificate ||
        _isTlsFailure(error.error);
  }
  return false;
}

/// Validated connection target extracted from the tile options.
class _PcStatsTarget {
  const _PcStatsTarget({
    required this.base,
    required this.pin,
    required this.token,
  });

  final Uri base;
  final String pin;
  final String token;

  String get clientKey => '${base.toString()}\n$pin';
}

_PcStatsTarget _resolvePcStatsTarget(DashboardWidgetContext w) {
  final rawAddress = w.option<String>('address', '').trim();
  if (rawAddress.isEmpty) {
    throw const PcStatsConfigurationException.addressMissing();
  }
  final base = parsePcStatsAddress(rawAddress);
  if (base == null) {
    throw const PcStatsConfigurationException.addressInvalid();
  }
  final rawFingerprint = _optionFingerprint(w);
  if (rawFingerprint.isEmpty) {
    throw const PcStatsConfigurationException.fingerprintMissing();
  }
  final pin = normalizePcStatsFingerprint(rawFingerprint);
  if (pin == null) {
    throw const PcStatsConfigurationException.fingerprintInvalid();
  }
  return _PcStatsTarget(
    base: base,
    pin: pin,
    token: w.option<String>('token', '').trim(),
  );
}

/// Reads a fixed endpoint (`/v1/stats` or `/v1/health`) from the configured
/// host with the same timeouts, redirects disabled and optional Bearer token.
/// Validates the address and fingerprint before using [dio] or creating a
/// temporary client when none is supplied. The tile always passes its owned
/// client; a one-off caller without [dio] gets a temporary client closed after
/// the request. Never includes the token in error messages.
Future<String> _fetchPcStatsBody(
  DashboardWidgetContext w,
  String path, {
  Dio? dio,
}) async {
  final target = _resolvePcStatsTarget(w);
  final token = target.token;
  final client = dio ?? pcStatsHttpClient(target.base, target.pin);
  try {
    final Response<dynamic> response;
    try {
      response = await client.get<dynamic>(
        target.base.replace(path: path).toString(),
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: false,
          headers: <String, dynamic>{
            if (token.isNotEmpty) 'Authorization': 'Bearer $token',
          },
        ),
      );
    } on DioException catch (error) {
      _throwMappedDio(error);
    }
    final status = response.statusCode;
    if (status != 200) throw PcStatsHttpException(status);
    final data = response.data;
    return data is String ? data : (data == null ? '' : jsonEncode(data));
  } finally {
    if (dio == null) client.close(force: true);
  }
}

/// Reads `GET /v1/stats` from the configured host and parses the response.
///
/// The widget tile passes its owned [dio] so polling never creates a client
/// per request (dms1e4/PFMonitor#61).
Future<PcStatsSnapshot> fetchPcStats(
  DashboardWidgetContext w, {
  Dio? dio,
}) async {
  final body = await _fetchPcStatsBody(w, '/v1/stats', dio: dio);
  return PcStatsSnapshot.parse(body);
}

/// Reads `GET /v1/health` from the configured host: explicit check of
/// reachability, TLS and authentication without sampling sensors.
///
/// The widget tile reuses the same owned [dio] as polling
/// (dms1e4/PFMonitor#61).
Future<PcStatsHealth> fetchPcStatsHealth(
  DashboardWidgetContext w, {
  Dio? dio,
}) async {
  final body = await _fetchPcStatsBody(w, '/v1/health', dio: dio);
  return PcStatsHealth.parse(body);
}

/// Formats the age of the reading, without presenting stale data as updated.
String formatPcStatsAge(Duration age) {
  final safe = age.isNegative ? Duration.zero : age;
  if (safe.inSeconds < 1) {
    return tr('widget.dms1e4_pc_stats.ageNow', 'now');
  }
  if (safe.inSeconds < 60) {
    return tr('widget.dms1e4_pc_stats.ageSeconds', '{n} s ago', {
      'n': safe.inSeconds,
    });
  }
  if (safe.inMinutes < 60) {
    return tr('widget.dms1e4_pc_stats.ageMinutes', '{n} min ago', {
      'n': safe.inMinutes,
    });
  }
  if (safe.inHours < 24) {
    return tr('widget.dms1e4_pc_stats.ageHours', '{n} h ago', {
      'n': safe.inHours,
    });
  }
  return tr('widget.dms1e4_pc_stats.ageDays', '{n} d ago', {'n': safe.inDays});
}

String pcStatsAgeLabel(Duration age, {required bool stale}) {
  final formatted = formatPcStatsAge(age);
  return stale
      ? tr('widget.dms1e4_pc_stats.lastData', 'Last data: {age}', {
          'age': formatted,
        })
      : tr('widget.dms1e4_pc_stats.updated', 'Updated {age}', {
          'age': formatted,
        });
}

enum PcStatsLevel { normal, warn, critical }

PcStatsLevel pcStatsUsageLevel(double? usage) {
  if (usage == null) return PcStatsLevel.normal;
  if (usage >= 90) return PcStatsLevel.critical;
  if (usage >= 70) return PcStatsLevel.warn;
  return PcStatsLevel.normal;
}

/// Distinct thresholds for core and hotspot temperatures: not interchangeable.
PcStatsLevel pcStatsTempLevel(double? temp, {String? tempKind}) {
  if (temp == null) return PcStatsLevel.normal;
  final hotspot = tempKind == 'hotspot';
  final warnAt = hotspot ? 90.0 : 75.0;
  final criticalAt = hotspot ? 100.0 : 85.0;
  if (temp >= criticalAt) return PcStatsLevel.critical;
  if (temp >= warnAt) return PcStatsLevel.warn;
  return PcStatsLevel.normal;
}

Color pcStatsLevelColor(PcStatsLevel level, DashboardTheme theme) {
  final status = StatusColours.of(theme);
  switch (level) {
    case PcStatsLevel.normal:
      return theme.textPrimary;
    case PcStatsLevel.warn:
      return status.warn;
    case PcStatsLevel.critical:
      return status.bad;
  }
}

int _refreshSecondsOf(DashboardWidgetContext w) {
  final raw = w.config.options['refresh'];
  final text = raw is num
      ? raw.toInt().toString()
      : (raw is String ? raw : '2');
  final parsed = int.tryParse(text.trim());
  return const <int>[2, 3, 5, 10].contains(parsed) ? parsed! : 2;
}

String _optionAddress(DashboardWidgetContext w) =>
    w.option<String>('address', '').trim();

String _optionToken(DashboardWidgetContext w) =>
    w.option<String>('token', '').trim();

String _optionFingerprint(DashboardWidgetContext w) =>
    w.option<String>('fingerprint', '').trim();

/// Widget tile: polls only when visible, with LRU cache and distinct states.
String? _pcStatsClientKeyForContext(DashboardWidgetContext w) {
  final base = parsePcStatsAddress(_optionAddress(w));
  final pin = normalizePcStatsFingerprint(_optionFingerprint(w));
  if (base == null || pin == null) return null;
  return '${base.toString()}\n$pin';
}

class PcStatsTile extends StatefulWidget {
  const PcStatsTile({
    super.key,
    required this.w,
    this.fetcher,
    this.healthFetcher,
    this.clientFactory,
    this.cache,
    this.clock,
  });

  final DashboardWidgetContext w;

  /// Data source replaceable in tests (default: [fetchPcStats]).
  final Future<PcStatsSnapshot> Function(DashboardWidgetContext w)? fetcher;

  /// Connection check replaceable in tests (default: [fetchPcStatsHealth]);
  /// starts only when the user taps the control.
  final Future<PcStatsHealth> Function(DashboardWidgetContext w)? healthFetcher;

  /// Pinned HTTP client factory replaceable in tests (default:
  /// [pcStatsHttpClient]). The tile owns at most one client per validated
  /// address/fingerprint pair and closes it in [dispose]
  /// (dms1e4/PFMonitor#61).
  final Dio Function(Uri base, String pin)? clientFactory;

  /// Cache replaceable in tests (default: [pcStatsCache]).
  final PcStatsCache? cache;

  /// Clock replaceable in tests for data age and freshness.
  final DateTime Function()? clock;

  @override
  State<PcStatsTile> createState() => _PcStatsTileState();
}

class _PcStatsTileState extends State<PcStatsTile>
    with PauseWhenHidden, ShownTimers {
  PcStatsSnapshot? _stats;
  DateTime? _fetchedAt;
  PcStatsError? _error;
  bool _inFlight = false;
  int _requestId = 0;
  Timer? _timer;
  PcStatsHealth? _health;
  PcStatsError? _healthError;
  bool _checkingHealth = false;
  int _healthRequestId = 0;
  Dio? _client;
  String? _clientKey;

  PcStatsCache get _cache => widget.cache ?? pcStatsCache;
  DateTime _now() => (widget.clock ?? DateTime.now)();

  /// Returns the pinned client owned by this tile for the current validated
  /// address and fingerprint, creating it at most once per configuration.
  Dio _ownedClientFor(DashboardWidgetContext w) {
    final target = _resolvePcStatsTarget(w);
    final existing = _client;
    if (existing != null && _clientKey == target.clientKey) {
      return existing;
    }
    _closeClient();
    final client = (widget.clientFactory ?? pcStatsHttpClient)(
      target.base,
      target.pin,
    );
    _client = client;
    _clientKey = target.clientKey;
    return client;
  }

  void _closeClient() {
    final client = _client;
    _client = null;
    _clientKey = null;
    if (client != null) client.close(force: true);
  }

  @override
  void initState() {
    super.initState();
    _loadCacheForCurrentAddress();
    // No requests in build: the first fetch starts after the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    _startTimer();
  }

  @override
  void didUpdateWidget(covariant PcStatsTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldUri = parsePcStatsAddress(_optionAddress(oldWidget.w));
    final newUri = parsePcStatsAddress(_optionAddress(widget.w));
    final oldMissing = _optionAddress(oldWidget.w).isEmpty;
    final newMissing = _optionAddress(widget.w).isEmpty;
    final destinationChanged =
        oldUri?.toString() != newUri?.toString() || oldMissing != newMissing;
    final tokenChanged = _optionToken(oldWidget.w) != _optionToken(widget.w);
    final fingerprintChanged =
        _optionFingerprint(oldWidget.w) != _optionFingerprint(widget.w);
    final clientChanged =
        _pcStatsClientKeyForContext(oldWidget.w) !=
            _pcStatsClientKeyForContext(widget.w) ||
        !identical(oldWidget.clientFactory, widget.clientFactory);

    if (clientChanged) _closeClient();

    if (destinationChanged) {
      _requestId++;
      _inFlight = false;
      _resetHealthCheck();
      _loadCacheForCurrentAddress();
      _scheduleRefresh();
    } else if (tokenChanged || fingerprintChanged) {
      _requestId++;
      _inFlight = false;
      _resetHealthCheck();
      _error = null;
      _scheduleRefresh();
    }

    if (_refreshSecondsOf(oldWidget.w) != _refreshSecondsOf(widget.w)) {
      _startTimer();
    }
  }

  @override
  void onShownChanged(bool shown) {
    super.onShownChanged(shown);
    if (shown) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      _scheduleRefresh();
    }
  }

  void _loadCacheForCurrentAddress() {
    final address = parsePcStatsAddress(_optionAddress(widget.w));
    final cached = address == null ? null : _cache.read(address);
    _stats = cached?.snapshot;
    _fetchedAt = cached?.fetchedAt;
    _error = null;
  }

  /// Cancels a running connection check or its result: the manual check is
  /// independent of polling and does not touch the cache.
  void _resetHealthCheck() {
    _healthRequestId++;
    _checkingHealth = false;
    _health = null;
    _healthError = null;
  }

  Future<void> _verifyConnection() async {
    if (!mounted || !shown || _checkingHealth) return;
    final rawAddress = _optionAddress(widget.w);
    if (parsePcStatsAddress(rawAddress) == null) return;
    final rawFingerprint = _optionFingerprint(widget.w);
    if (rawFingerprint.isEmpty ||
        normalizePcStatsFingerprint(rawFingerprint) == null) {
      return;
    }
    final id = ++_healthRequestId;
    setState(() {
      _checkingHealth = true;
      _health = null;
      _healthError = null;
    });
    try {
      final health = widget.healthFetcher != null
          ? await widget.healthFetcher!(widget.w)
          : await fetchPcStatsHealth(widget.w, dio: _ownedClientFor(widget.w));
      if (!mounted || id != _healthRequestId) return;
      setState(() {
        _checkingHealth = false;
        _health = health;
        _healthError = null;
      });
    } catch (error) {
      if (!mounted || id != _healthRequestId) return;
      setState(() {
        _checkingHealth = false;
        _health = null;
        _healthError = pcStatsErrorFor(error);
      });
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = everyWhileShown(
      Duration(seconds: _refreshSecondsOf(widget.w)),
      _refresh,
    );
  }

  void _scheduleRefresh() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  Future<void> _refresh() async {
    if (!mounted || !shown) return;
    final rawAddress = _optionAddress(widget.w);
    if (rawAddress.isEmpty) return;
    final address = parsePcStatsAddress(rawAddress);
    if (address == null) return;
    final rawFingerprint = _optionFingerprint(widget.w);
    if (rawFingerprint.isEmpty ||
        normalizePcStatsFingerprint(rawFingerprint) == null) {
      return;
    }
    if (_inFlight) return;

    final id = ++_requestId;
    _inFlight = true;
    try {
      final snapshot = widget.fetcher != null
          ? await widget.fetcher!(widget.w)
          : await fetchPcStats(widget.w, dio: _ownedClientFor(widget.w));
      if (!mounted || id != _requestId) return;
      final now = _now();
      _cache.write(address, snapshot, at: now);
      _resetHealthCheck();
      setState(() {
        _stats = snapshot;
        _fetchedAt = now;
        _error = null;
      });
    } catch (error) {
      if (!mounted || id != _requestId) return;
      setState(() {
        _error = pcStatsErrorFor(error);
      });
    } finally {
      if (id == _requestId) _inFlight = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _requestId++;
    _healthRequestId++;
    _inFlight = false;
    _closeClient();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.w.theme;
    final rawAddress = _optionAddress(widget.w);
    final address = parsePcStatsAddress(rawAddress);
    final rawFingerprint = _optionFingerprint(widget.w);
    final fingerprint = normalizePcStatsFingerprint(rawFingerprint);
    final stats = _stats;
    final fetchedAt = _fetchedAt;
    final error = _error;
    final now = _now();
    final age = fetchedAt == null
        ? null
        : (now.difference(fetchedAt).isNegative
              ? Duration.zero
              : now.difference(fetchedAt));
    final stale = age != null && age > pcStatsCacheFreshFor;
    final configuredName = widget.w.option<String>('name', '').trim();
    final title = configuredName.isNotEmpty
        ? configuredName
        : (stats != null && stats.host.isNotEmpty
              ? stats.host
              : tr('widget.dms1e4_pc_stats.name', 'PC stats'));

    if (rawAddress.isEmpty) {
      return _PcStatsMessageView(
        theme: theme,
        title: title,
        message: pcStatsMissingAddressMessage,
        icon: Icons.settings_ethernet,
      );
    }
    if (address == null) {
      return _PcStatsMessageView(
        theme: theme,
        title: title,
        message: pcStatsInvalidAddressMessage,
        icon: Icons.warning_amber_rounded,
        color: StatusColours.of(theme).warn,
      );
    }
    if (rawFingerprint.isEmpty) {
      return _PcStatsMessageView(
        theme: theme,
        title: title,
        message: pcStatsMissingFingerprintMessage,
        icon: Icons.fingerprint,
        color: StatusColours.of(theme).warn,
      );
    }
    if (fingerprint == null) {
      return _PcStatsMessageView(
        theme: theme,
        title: title,
        message: pcStatsInvalidFingerprintMessage,
        icon: Icons.fingerprint,
        color: StatusColours.of(theme).warn,
      );
    }

    if (stats == null) {
      if (error != null) {
        return _PcStatsMessageView(
          theme: theme,
          title: title,
          message: error.message,
          icon: _errorIcon(error.kind),
          color: StatusColours.of(theme).bad,
          onVerify: () {
            _verifyConnection();
          },
          verifying: _checkingHealth,
          verifyMessage: _health != null
              ? pcStatsConnectionOkMessage(_health!)
              : _healthError?.message,
          verifyIsError: _healthError != null,
        );
      }
      return _PcStatsMessageView(
        theme: theme,
        title: title,
        message: pcStatsLoadingMessage,
        progress: true,
      );
    }

    final cpuTempUnavailable =
        stats.cpu.temp == null &&
        stats.hasIssue(pcStatsIssueCpuTempUnavailable);
    return _PcStatsDataView(
      theme: theme,
      stats: stats,
      title: title,
      age: age ?? Duration.zero,
      stale: stale,
      error: error,
      cpuTempUnavailableNote: cpuTempUnavailable
          ? pcStatsCpuTempUnavailableNote
          : null,
    );
  }
}

IconData _errorIcon(PcStatsErrorKind kind) {
  switch (kind) {
    case PcStatsErrorKind.configurationMissing:
    case PcStatsErrorKind.configurationInvalid:
      return Icons.settings_ethernet;
    case PcStatsErrorKind.fingerprintMissing:
    case PcStatsErrorKind.fingerprintInvalid:
      return Icons.fingerprint;
    case PcStatsErrorKind.tls:
      return Icons.gpp_bad_outlined;
    case PcStatsErrorKind.unauthorized:
      return Icons.lock_outline;
    case PcStatsErrorKind.http:
      return Icons.error_outline;
    case PcStatsErrorKind.unsupportedSchema:
      return Icons.system_update_alt_outlined;
    case PcStatsErrorKind.invalidResponse:
      return Icons.report_gmailerrorred_outlined;
    case PcStatsErrorKind.timeout:
      return Icons.timer_off_outlined;
    case PcStatsErrorKind.unreachable:
      return Icons.cloud_off_outlined;
  }
}

const double _pcStatsMinTextPx = 10.5;
const double _pcStatsMinValuePx = 18.0;

double _pcStatsTextScale(BuildContext context) {
  final scale = MediaQuery.textScalerOf(context).scale(1.0);
  return scale <= 0 ? 1.0 : scale;
}

TextStyle _pcStatsMergedStyle(BuildContext context, TextStyle style) =>
    DefaultTextStyle.of(context).style.merge(style);

Size _pcStatsMeasure(
  BuildContext context,
  String text,
  TextStyle style, {
  double maxWidth = double.infinity,
  int? maxLines,
}) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: _pcStatsMergedStyle(context, style)),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: maxLines,
    ellipsis: maxLines == null ? null : '…',
  );
  painter.layout(maxWidth: math.max(0.0, maxWidth));
  final size = Size(painter.width, painter.height);
  painter.dispose();
  return size;
}

double _pcStatsFitBase({
  required double minBase,
  required double maxBase,
  required bool Function(double base) fits,
}) {
  if (maxBase <= minBase) return minBase;
  if (!fits(minBase)) return minBase;
  if (fits(maxBase)) return maxBase;
  var lo = minBase;
  var hi = maxBase;
  for (var i = 0; i < 18; i++) {
    final mid = (lo + hi) / 2;
    if (fits(mid)) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return lo;
}

class _PcStatsMessageView extends StatelessWidget {
  const _PcStatsMessageView({
    required this.theme,
    required this.title,
    required this.message,
    this.icon,
    this.color,
    this.progress = false,
    this.onVerify,
    this.verifying = false,
    this.verifyMessage,
    this.verifyIsError = false,
  });

  final DashboardTheme theme;
  final String title;
  final String message;
  final IconData? icon;
  final Color? color;
  final bool progress;
  final VoidCallback? onVerify;
  final bool verifying;
  final String? verifyMessage;
  final bool verifyIsError;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final rawScale = media.textScaler.scale(1.0);
    final scaler = rawScale > pcStatsMaxTextScale
        ? TextScaler.linear(pcStatsMaxTextScale)
        : media.textScaler;
    return MediaQuery(
      data: media.copyWith(textScaler: scaler),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth <= 0 || constraints.maxHeight <= 0) {
            return const SizedBox.shrink();
          }
          final width = constraints.maxWidth;
          final height = constraints.maxHeight;
          final minSide = math.min(width, height);
          final pad = (minSide * 0.055).clamp(6.0, 14.0).toDouble();
          final innerW = math.max(0.0, width - pad * 2);
          final innerH = math.max(0.0, height - pad * 2);
          if (innerW <= 0 || innerH <= 0) return const SizedBox.shrink();

          final gap = (math.min(innerW, innerH) * 0.03)
              .clamp(3.0, 7.0)
              .toDouble();
          final scale = _pcStatsTextScale(context);
          final status = StatusColours.of(theme);
          final iconColor = color ?? theme.textSecondary;
          final wide = innerW >= 280 && innerW >= innerH * 1.35;

          final preferredTitle = (minSide * 0.05).clamp(12.0, 17.0).toDouble();
          final preferredMessage = (minSide * 0.06)
              .clamp(13.0, 17.0)
              .toDouble();
          final preferredButton = (minSide * 0.05).clamp(11.5, 14.0).toDouble();
          final preferredResult = (minSide * 0.048)
              .clamp(11.0, 13.0)
              .toDouble();

          final indicatorSize = (minSide * 0.11).clamp(18.0, 32.0).toDouble();
          final buttonLabel = verifying
              ? pcStatsVerifyingMessage
              : pcStatsVerifyConnectionLabel;
          final messageMaxLines = wide ? 3 : (innerH >= 300 ? 5 : 4);
          final titleMaxLines = wide ? 2 : 1;
          const resultMaxLines = 2;
          final leftW = wide
              ? (innerW * 0.30).clamp(72.0, 220.0).toDouble()
              : innerW;
          final rightW = wide ? math.max(1.0, innerW - leftW - gap) : innerW;

          TextStyle titleStyle(double base) => TextStyle(
            color: theme.textSecondary,
            fontSize: base,
            fontWeight: FontWeight.w600,
            height: 1.15,
          );
          TextStyle messageStyle(double base) => TextStyle(
            color: color ?? theme.textPrimary,
            fontSize: base,
            height: 1.25,
          );
          TextStyle buttonStyle(double base) => TextStyle(
            fontSize: base,
            fontWeight: FontWeight.w600,
            height: 1.15,
          );
          TextStyle resultStyle(double base) => TextStyle(
            color: verifyIsError ? status.bad : status.good,
            fontSize: base,
            fontWeight: FontWeight.w600,
            height: 1.2,
          );

          _MessagePlan? planAt(double factor) {
            final titleBase = preferredTitle * factor;
            final messageBase = preferredMessage * factor;
            final buttonBase = preferredButton * factor;
            final resultBase = preferredResult * factor;

            final titleHeight =
                _pcStatsMeasure(
                  context,
                  title,
                  titleStyle(titleBase),
                  maxWidth: wide ? leftW : innerW,
                  maxLines: titleMaxLines,
                ).height +
                0.5;
            final messageHeight =
                _pcStatsMeasure(
                  context,
                  message,
                  messageStyle(messageBase),
                  maxWidth: rightW,
                  maxLines: messageMaxLines,
                ).height +
                0.5;

            var buttonHeight = 0.0;
            var buttonIconSize = 0.0;
            if (onVerify != null) {
              buttonIconSize = (buttonBase * scale * 1.15)
                  .clamp(13.0, 20.0)
                  .toDouble();
              final labelSize = _pcStatsMeasure(
                context,
                buttonLabel,
                buttonStyle(buttonBase),
                maxWidth: rightW,
                maxLines: 1,
              );
              final needed = buttonIconSize + 8 + labelSize.width + 16 + 2;
              if (needed > rightW + 0.5) return null;
              buttonHeight = math.max(buttonIconSize, labelSize.height) + 10;
            }

            var resultHeight = 0.0;
            if (verifyMessage != null) {
              resultHeight =
                  _pcStatsMeasure(
                    context,
                    verifyMessage!,
                    resultStyle(resultBase),
                    maxWidth: rightW,
                    maxLines: resultMaxLines,
                  ).height +
                  0.5;
            }

            final itemGap = (gap * 0.6).clamp(2.0, 5.0).toDouble();
            if (wide) {
              final leftHeight = indicatorSize + itemGap + titleHeight;
              if (leftHeight > innerH + 0.5) return null;
              var rightHeight = messageHeight;
              if (onVerify != null) rightHeight += itemGap + buttonHeight;
              if (verifyMessage != null) rightHeight += itemGap + resultHeight;
              if (rightHeight > innerH + 0.5) return null;
            } else {
              var totalHeight =
                  indicatorSize +
                  itemGap +
                  titleHeight +
                  itemGap +
                  messageHeight;
              if (onVerify != null) totalHeight += itemGap + buttonHeight;
              if (verifyMessage != null) totalHeight += itemGap + resultHeight;
              if (totalHeight > innerH + 0.5) return null;
            }

            return _MessagePlan(
              titleBase: titleBase,
              messageBase: messageBase,
              buttonBase: buttonBase,
              resultBase: resultBase,
              buttonIconSize: buttonIconSize,
              buttonHeight: buttonHeight,
              titleHeight: titleHeight,
              messageHeight: messageHeight,
              resultHeight: resultHeight,
              itemGap: itemGap,
              leftWidth: leftW,
              rightWidth: rightW,
              indicatorSize: indicatorSize,
              buttonLabel: buttonLabel,
            );
          }

          var minFactor = <double>[
            _pcStatsMinTextPx / (preferredTitle * scale),
            _pcStatsMinTextPx / (preferredMessage * scale),
            if (onVerify != null) _pcStatsMinTextPx / (preferredButton * scale),
            if (verifyMessage != null)
              _pcStatsMinTextPx / (preferredResult * scale),
          ].reduce(math.max);
          while (planAt(minFactor) == null && minFactor > 0.25) {
            minFactor *= 0.9;
          }
          final maxFactor = math.max(1.0, minFactor);
          final chosenFactor = planAt(minFactor) == null
              ? minFactor
              : _pcStatsFitBase(
                  minBase: minFactor,
                  maxBase: maxFactor,
                  fits: (factor) => planAt(factor) != null,
                );
          final plan = planAt(chosenFactor) ?? planAt(minFactor)!;

          final indicator = SizedBox(
            width: plan.indicatorSize,
            height: plan.indicatorSize,
            child: Center(
              child: progress
                  ? CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: theme.accent,
                    )
                  : (icon != null
                        ? Icon(icon, size: plan.indicatorSize, color: iconColor)
                        : null),
            ),
          );

          final titleWidget = Text(
            title,
            textAlign: TextAlign.center,
            maxLines: titleMaxLines,
            overflow: TextOverflow.ellipsis,
            style: titleStyle(plan.titleBase),
          );

          final messageWidget = Tooltip(
            message: message,
            child: Text(
              message,
              textAlign: wide ? TextAlign.left : TextAlign.center,
              maxLines: messageMaxLines,
              overflow: TextOverflow.ellipsis,
              style: messageStyle(plan.messageBase),
            ),
          );

          final buttonWidget = onVerify == null
              ? null
              : SizedBox(
                  height: plan.buttonHeight,
                  child: TextButton.icon(
                    key: pcStatsVerifyKey,
                    onPressed: verifying ? null : onVerify,
                    icon: Icon(Icons.network_check, size: plan.buttonIconSize),
                    label: Text(
                      plan.buttonLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    style: TextButton.styleFrom(
                      foregroundColor: theme.accent,
                      disabledForegroundColor: theme.textSecondary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: buttonStyle(plan.buttonBase),
                    ),
                  ),
                );

          final resultWidget = verifyMessage == null
              ? null
              : SizedBox(
                  width: plan.rightWidth,
                  child: Text(
                    verifyMessage!,
                    key: pcStatsVerifyResultKey,
                    textAlign: wide ? TextAlign.left : TextAlign.center,
                    maxLines: resultMaxLines,
                    overflow: TextOverflow.ellipsis,
                    style: resultStyle(plan.resultBase),
                  ),
                );

          final Widget content;
          if (wide) {
            final left = SizedBox(
              width: plan.leftWidth,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(child: indicator),
                  SizedBox(height: plan.itemGap),
                  titleWidget,
                ],
              ),
            );
            final right = Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  messageWidget,
                  if (buttonWidget != null) ...[
                    SizedBox(height: plan.itemGap),
                    Align(alignment: Alignment.centerLeft, child: buttonWidget),
                  ],
                  if (resultWidget != null) ...[
                    SizedBox(height: plan.itemGap),
                    resultWidget,
                  ],
                ],
              ),
            );
            content = SizedBox(
              width: innerW,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  left,
                  SizedBox(width: gap),
                  right,
                ],
              ),
            );
          } else {
            content = SizedBox(
              width: innerW,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  indicator,
                  SizedBox(height: plan.itemGap),
                  titleWidget,
                  SizedBox(height: plan.itemGap),
                  messageWidget,
                  if (buttonWidget != null) ...[
                    SizedBox(height: plan.itemGap),
                    Center(child: buttonWidget),
                  ],
                  if (resultWidget != null) ...[
                    SizedBox(height: plan.itemGap),
                    resultWidget,
                  ],
                ],
              ),
            );
          }

          return Padding(
            padding: EdgeInsets.all(pad),
            child: Center(child: content),
          );
        },
      ),
    );
  }
}

class _MessagePlan {
  const _MessagePlan({
    required this.titleBase,
    required this.messageBase,
    required this.buttonBase,
    required this.resultBase,
    required this.buttonIconSize,
    required this.buttonHeight,
    required this.titleHeight,
    required this.messageHeight,
    required this.resultHeight,
    required this.itemGap,
    required this.leftWidth,
    required this.rightWidth,
    required this.indicatorSize,
    required this.buttonLabel,
  });

  final double titleBase;
  final double messageBase;
  final double buttonBase;
  final double resultBase;
  final double buttonIconSize;
  final double buttonHeight;
  final double titleHeight;
  final double messageHeight;
  final double resultHeight;
  final double itemGap;
  final double leftWidth;
  final double rightWidth;
  final double indicatorSize;
  final String buttonLabel;
}

class _PcStatsDataView extends StatelessWidget {
  const _PcStatsDataView({
    required this.theme,
    required this.stats,
    required this.title,
    required this.age,
    required this.stale,
    required this.error,
    this.cpuTempUnavailableNote,
  });

  final DashboardTheme theme;
  final PcStatsSnapshot stats;
  final String title;
  final Duration age;
  final bool stale;
  final PcStatsError? error;
  final String? cpuTempUnavailableNote;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final rawScale = media.textScaler.scale(1.0);
    final scaler = rawScale > pcStatsMaxTextScale
        ? TextScaler.linear(pcStatsMaxTextScale)
        : media.textScaler;
    return MediaQuery(
      data: media.copyWith(textScaler: scaler),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth <= 0 || constraints.maxHeight <= 0) {
            return const SizedBox.shrink();
          }
          final width = constraints.maxWidth;
          final height = constraints.maxHeight;
          final minSide = math.min(width, height);
          final pad = (minSide * 0.055).clamp(6.0, 14.0).toDouble();
          final innerW = math.max(0.0, width - pad * 2);
          final innerH = math.max(0.0, height - pad * 2);
          if (innerW <= 0 || innerH <= 0) return const SizedBox.shrink();

          final aspect = innerW / innerH;
          final gap = (math.min(innerW, innerH) * 0.03)
              .clamp(3.0, 6.0)
              .toDouble();
          final compactHeight = innerH < 220;
          final footerLines =
              (error != null ? 1 : 0) +
              (cpuTempUnavailableNote != null ? 1 : 0);
          final footerMaxLines = compactHeight
              ? 1
              : (aspect < 0.75 || innerH > 450 ? 3 : 2);
          final footerBudget = footerLines == 0
              ? 0.0
              : innerH *
                    (compactHeight
                        ? (footerLines > 1 ? 0.20 : 0.15)
                        : (footerLines > 1 ? 0.30 : 0.24));
          final footerPlan = _planPcStatsFooter(
            context: context,
            width: innerW,
            error: error?.message,
            note: cpuTempUnavailableNote,
            budget: footerBudget,
            maxLines: footerMaxLines,
          );

          final headerMaxHeight =
              innerH * (footerPlan.height > 0 ? 0.19 : 0.24);
          final ageLabel = pcStatsAgeLabel(age, stale: stale);
          final headerPlan = _planPcStatsHeader(
            context: context,
            theme: theme,
            title: title,
            ageLabel: ageLabel,
            stale: stale,
            width: innerW,
            minSide: minSide,
            maxHeight: headerMaxHeight,
            preferStacked: innerW < 280 && innerH >= 260,
          );

          final status = StatusColours.of(theme);
          final useColumns = aspect >= 1.22;
          final cpuCard = _PcStatsMetricCard(
            theme: theme,
            label: tr('widget.dms1e4_pc_stats.cpu', 'CPU'),
            name: stats.cpu.name,
            usage: stats.cpu.usage,
            temp: stats.cpu.temp,
            tempKind: 'core',
            tempTooltip:
                stats.cpu.temp == null &&
                    stats.hasIssue(pcStatsIssueCpuTempUnavailable)
                ? pcStatsCpuTempUnavailableTooltip
                : tr(
                    'widget.dms1e4_pc_stats.cpuTemperature',
                    'CPU temperature',
                  ),
          );
          final gpuCard = _PcStatsMetricCard(
            theme: theme,
            label: tr('widget.dms1e4_pc_stats.gpu', 'GPU'),
            name: stats.gpu.name,
            usage: stats.gpu.usage,
            temp: stats.gpu.temp,
            tempKind: stats.gpu.tempKind,
            tempTooltip: stats.gpu.tempKind == 'hotspot'
                ? tr(
                    'widget.dms1e4_pc_stats.gpuTemperatureHotspot',
                    'GPU temperature (hotspot)',
                  )
                : tr(
                    'widget.dms1e4_pc_stats.gpuTemperatureCore',
                    'GPU temperature (core)',
                  ),
          );
          final metrics = useColumns
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: cpuCard),
                    SizedBox(width: gap),
                    Expanded(child: gpuCard),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: cpuCard),
                    SizedBox(height: gap),
                    Expanded(child: gpuCard),
                  ],
                );

          return Padding(
            padding: EdgeInsets.all(pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Header(
                  theme: theme,
                  title: title,
                  ageLabel: ageLabel,
                  stale: stale,
                  warnColor: status.warn,
                  plan: headerPlan,
                ),
                SizedBox(height: gap),
                Expanded(
                  child: Opacity(
                    key: pcStatsMetricsKey,
                    opacity: stale ? 0.55 : 1.0,
                    child: metrics,
                  ),
                ),
                if (footerPlan.height > 0) ...[
                  SizedBox(height: gap),
                  _PcStatsFooter(
                    theme: theme,
                    error: error?.message,
                    note: cpuTempUnavailableNote,
                    noteTooltip: pcStatsCpuTempUnavailableTooltip,
                    plan: footerPlan,
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PcStatsHeaderPlan {
  const _PcStatsHeaderPlan({
    required this.stacked,
    required this.titleSize,
    required this.ageSize,
    required this.iconSize,
    required this.iconGap,
    required this.lineGap,
    required this.titleHeight,
    required this.ageHeight,
    required this.ageWidth,
    required this.height,
  });

  final bool stacked;
  final double titleSize;
  final double ageSize;
  final double iconSize;
  final double iconGap;
  final double lineGap;
  final double titleHeight;
  final double ageHeight;
  final double ageWidth;
  final double height;
}

TextStyle _pcStatsHeaderTitleStyle(DashboardTheme theme, double size) =>
    TextStyle(
      color: theme.textPrimary,
      fontSize: size,
      fontWeight: FontWeight.w700,
      height: 1.15,
    );

TextStyle _pcStatsHeaderAgeStyle(
  DashboardTheme theme,
  double size,
  bool stale,
) => TextStyle(
  color: stale ? StatusColours.of(theme).warn : theme.textSecondary,
  fontSize: size,
  fontWeight: stale ? FontWeight.w600 : FontWeight.w400,
  height: 1.2,
);

_PcStatsHeaderPlan _planPcStatsHeader({
  required BuildContext context,
  required DashboardTheme theme,
  required String title,
  required String ageLabel,
  required bool stale,
  required double width,
  required double minSide,
  required double maxHeight,
  required bool preferStacked,
}) {
  final scale = _pcStatsTextScale(context);
  final minBase = _pcStatsMinTextPx / scale;
  final preferredTitle = (minSide * 0.045).clamp(12.0, 18.0).toDouble();
  final preferredAge = (preferredTitle * 0.82).clamp(11.0, 13.0).toDouble();
  final minFactor = <double>[
    minBase / preferredTitle,
    minBase / preferredAge,
  ].reduce(math.max);
  final maxFactor = math.max(1.0, minFactor);
  final usableWidth = math.max(1.0, width - 2.0);

  double iconFor(double titleBase) =>
      (titleBase * scale * 1.12).clamp(12.0, 28.0).toDouble();
  double gapFor(double titleBase) =>
      (titleBase * scale * 0.42).clamp(3.0, 8.0).toDouble();

  bool fits(bool stacked, double factor) {
    final titleBase = preferredTitle * factor;
    final ageBase = preferredAge * factor;
    final titleStyle = _pcStatsHeaderTitleStyle(theme, titleBase);
    final ageStyle = _pcStatsHeaderAgeStyle(theme, ageBase, stale);
    final iconSize = iconFor(titleBase);
    final iconGap = gapFor(titleBase);
    final ageNatural = _pcStatsMeasure(
      context,
      ageLabel,
      ageStyle,
      maxWidth: double.infinity,
      maxLines: 1,
    );
    if (stacked) {
      final titleMaxW = math.max(1.0, usableWidth - iconSize - iconGap);
      final titleSize = _pcStatsMeasure(
        context,
        title,
        titleStyle,
        maxWidth: titleMaxW,
        maxLines: 1,
      );
      final ageSize = _pcStatsMeasure(
        context,
        ageLabel,
        ageStyle,
        maxWidth: usableWidth,
        maxLines: 1,
      );
      final lineGap = (titleBase * scale * 0.16).clamp(1.5, 4.0).toDouble();
      final height = titleSize.height + lineGap + ageSize.height;
      return ageNatural.width <= usableWidth + 0.5 && height <= maxHeight + 0.5;
    }
    final ageGap = gapFor(titleBase);
    final titleHeight = _pcStatsMeasure(
      context,
      title,
      titleStyle,
      maxWidth: double.infinity,
      maxLines: 1,
    ).height;
    final minTitleWidth = usableWidth * 0.22;
    final widthNeeded =
        iconSize + iconGap + ageGap + ageNatural.width + minTitleWidth;
    if (widthNeeded > usableWidth + 0.5) return false;
    final height = math.max(iconSize, math.max(titleHeight, ageNatural.height));
    return height <= maxHeight + 0.5;
  }

  var stacked = preferStacked;
  if (!fits(stacked, minFactor) && fits(!stacked, minFactor)) {
    stacked = !stacked;
  }
  var factor = fits(stacked, minFactor)
      ? _pcStatsFitBase(
          minBase: minFactor,
          maxBase: maxFactor,
          fits: (value) => fits(stacked, value),
        )
      : minFactor;
  var shrink = factor;
  while (!fits(stacked, shrink) && shrink > 0.2) {
    shrink *= 0.9;
  }
  factor = fits(stacked, shrink) ? shrink : factor;

  final titleSize = preferredTitle * factor;
  final ageSize = preferredAge * factor;
  final titleStyle = _pcStatsHeaderTitleStyle(theme, titleSize);
  final ageStyle = _pcStatsHeaderAgeStyle(theme, ageSize, stale);
  final iconSize = iconFor(titleSize);
  final iconGap = gapFor(titleSize);
  final ageNatural = _pcStatsMeasure(
    context,
    ageLabel,
    ageStyle,
    maxWidth: double.infinity,
    maxLines: 1,
  );
  final titleHeight = _pcStatsMeasure(
    context,
    title,
    titleStyle,
    maxWidth: double.infinity,
    maxLines: 1,
  ).height;
  if (stacked) {
    final titleMaxW = math.max(1.0, usableWidth - iconSize - iconGap);
    final titleWrapped = _pcStatsMeasure(
      context,
      title,
      titleStyle,
      maxWidth: titleMaxW,
      maxLines: 1,
    );
    final lineGap = (titleSize * scale * 0.16).clamp(1.5, 4.0).toDouble();
    final ageH = _pcStatsMeasure(
      context,
      ageLabel,
      ageStyle,
      maxWidth: usableWidth,
      maxLines: 1,
    ).height;
    return _PcStatsHeaderPlan(
      stacked: true,
      titleSize: titleSize,
      ageSize: ageSize,
      iconSize: iconSize,
      iconGap: iconGap,
      lineGap: lineGap,
      titleHeight: titleWrapped.height,
      ageHeight: ageH,
      ageWidth: usableWidth,
      height: titleWrapped.height + lineGap + ageH,
    );
  }
  return _PcStatsHeaderPlan(
    stacked: false,
    titleSize: titleSize,
    ageSize: ageSize,
    iconSize: iconSize,
    iconGap: iconGap,
    lineGap: 0,
    titleHeight: titleHeight,
    ageHeight: ageNatural.height,
    ageWidth: math.min(
      ageNatural.width + 1.0,
      math.max(0.0, usableWidth - iconSize - iconGap * 2),
    ),
    height: math.max(iconSize, math.max(titleHeight, ageNatural.height)),
  );
}

class _Header extends StatelessWidget {
  const _Header({
    required this.theme,
    required this.title,
    required this.ageLabel,
    required this.stale,
    required this.warnColor,
    required this.plan,
  });

  final DashboardTheme theme;
  final String title;
  final String ageLabel;
  final bool stale;
  final Color warnColor;
  final _PcStatsHeaderPlan plan;

  @override
  Widget build(BuildContext context) {
    final titleWidget = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: _pcStatsHeaderTitleStyle(theme, plan.titleSize),
    );
    final ageWidget = Text(
      ageLabel,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: _pcStatsHeaderAgeStyle(
        theme,
        plan.ageSize,
        stale,
      ).copyWith(color: stale ? warnColor : theme.textSecondary),
    );
    final icon = Icon(
      Icons.desktop_windows_outlined,
      size: plan.iconSize,
      color: theme.textSecondary,
    );
    if (plan.stacked) {
      return SizedBox(
        height: plan.height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              height: plan.titleHeight,
              child: Row(
                children: [
                  icon,
                  SizedBox(width: plan.iconGap),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: titleWidget,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: plan.lineGap),
            SizedBox(
              height: plan.ageHeight,
              child: Align(alignment: Alignment.centerRight, child: ageWidget),
            ),
          ],
        ),
      );
    }
    return SizedBox(
      height: plan.height,
      child: Row(
        children: [
          icon,
          SizedBox(width: plan.iconGap),
          Expanded(
            child: Align(alignment: Alignment.centerLeft, child: titleWidget),
          ),
          SizedBox(width: plan.iconGap),
          SizedBox(
            width: plan.ageWidth,
            child: Align(alignment: Alignment.centerRight, child: ageWidget),
          ),
        ],
      ),
    );
  }
}

class _PcStatsFooterPlan {
  const _PcStatsFooterPlan({
    required this.baseSize,
    required this.maxLines,
    required this.iconSize,
    required this.iconGap,
    required this.errorHeight,
    required this.noteHeight,
    required this.gap,
    required this.height,
  });

  static const empty = _PcStatsFooterPlan(
    baseSize: 0,
    maxLines: 0,
    iconSize: 0,
    iconGap: 0,
    errorHeight: 0,
    noteHeight: 0,
    gap: 0,
    height: 0,
  );

  final double baseSize;
  final int maxLines;
  final double iconSize;
  final double iconGap;
  final double errorHeight;
  final double noteHeight;
  final double gap;
  final double height;
}

TextStyle _pcStatsErrorStyle(double size) =>
    TextStyle(fontSize: size, height: 1.18, fontWeight: FontWeight.w600);

TextStyle _pcStatsNoticeStyle(double size) =>
    TextStyle(fontSize: size, height: 1.18, fontWeight: FontWeight.w500);

_PcStatsFooterPlan _planPcStatsFooter({
  required BuildContext context,
  required double width,
  required String? error,
  required String? note,
  required double budget,
  required int maxLines,
}) {
  if (error == null && note == null) return _PcStatsFooterPlan.empty;
  final scale = _pcStatsTextScale(context);
  final minBase = _pcStatsMinTextPx / scale;
  const preferredBase = 12.0;

  double iconFor(double base) =>
      (base * scale * 1.08).clamp(11.0, 18.0).toDouble();
  double gapFor(double base) =>
      (base * scale * 0.38).clamp(3.0, 7.0).toDouble();

  double textWidthFor(double base) {
    final icon = iconFor(base);
    final iconGap = gapFor(base);
    return math.max(1.0, width - icon - iconGap - 1.0);
  }

  ({double errorHeight, double noteHeight, double icon, double iconGap})
  measureAt(double base, int lines) {
    final icon = iconFor(base);
    final iconGap = gapFor(base);
    final textW = textWidthFor(base);
    final errorH = error == null
        ? 0.0
        : _pcStatsMeasure(
                context,
                error,
                _pcStatsErrorStyle(base),
                maxWidth: textW,
                maxLines: lines,
              ).height +
              0.5;
    final noteH = note == null
        ? 0.0
        : _pcStatsMeasure(
                context,
                note,
                _pcStatsNoticeStyle(base),
                maxWidth: textW,
                maxLines: lines,
              ).height +
              0.5;
    return (
      errorHeight: errorH,
      noteHeight: noteH,
      icon: icon,
      iconGap: iconGap,
    );
  }

  bool fits(double base, int lines) {
    final m = measureAt(base, lines);
    final gap = error != null && note != null ? 2.0 : 0.0;
    return m.errorHeight + m.noteHeight + gap <= budget + 0.5;
  }

  var lines = maxLines;
  if (!fits(minBase, lines)) lines = 1;
  final base = fits(minBase, lines)
      ? _pcStatsFitBase(
          minBase: minBase,
          maxBase: math.max(minBase, preferredBase),
          fits: (value) => fits(value, lines),
        )
      : minBase;
  final m = measureAt(base, lines);
  final gap = error != null && note != null ? 2.0 : 0.0;
  return _PcStatsFooterPlan(
    baseSize: base,
    maxLines: lines,
    iconSize: m.icon,
    iconGap: m.iconGap,
    errorHeight: m.errorHeight,
    noteHeight: m.noteHeight,
    gap: gap,
    height: m.errorHeight + m.noteHeight + gap,
  );
}

class _PcStatsFooter extends StatelessWidget {
  const _PcStatsFooter({
    required this.theme,
    required this.error,
    required this.note,
    required this.noteTooltip,
    required this.plan,
  });

  final DashboardTheme theme;
  final String? error;
  final String? note;
  final String noteTooltip;
  final _PcStatsFooterPlan plan;

  @override
  Widget build(BuildContext context) {
    final status = StatusColours.of(theme);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null)
          SizedBox(
            height: plan.errorHeight,
            child: _ErrorLine(
              theme: theme,
              message: error!,
              badColor: status.bad,
              fontSize: plan.baseSize,
              maxLines: plan.maxLines,
              iconSize: plan.iconSize,
              iconGap: plan.iconGap,
            ),
          ),
        if (error != null && note != null) SizedBox(height: plan.gap),
        if (note != null)
          SizedBox(
            height: plan.noteHeight,
            child: _NoticeLine(
              theme: theme,
              message: note!,
              tooltip: noteTooltip,
              fontSize: plan.baseSize,
              maxLines: plan.maxLines,
              iconSize: plan.iconSize,
              iconGap: plan.iconGap,
            ),
          ),
      ],
    );
  }
}

class _ErrorLine extends StatelessWidget {
  const _ErrorLine({
    required this.theme,
    required this.message,
    required this.badColor,
    required this.fontSize,
    required this.maxLines,
    required this.iconSize,
    required this.iconGap,
  });

  final DashboardTheme theme;
  final String message;
  final Color badColor;
  final double fontSize;
  final int maxLines;
  final double iconSize;
  final double iconGap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: message,
      child: Row(
        children: [
          Icon(Icons.error_outline, size: iconSize, color: badColor),
          SizedBox(width: iconGap),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                message,
                key: pcStatsErrorKey,
                maxLines: maxLines,
                overflow: TextOverflow.ellipsis,
                style: _pcStatsErrorStyle(fontSize).copyWith(color: badColor),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NoticeLine extends StatelessWidget {
  const _NoticeLine({
    required this.theme,
    required this.message,
    required this.tooltip,
    required this.fontSize,
    required this.maxLines,
    required this.iconSize,
    required this.iconGap,
  });

  final DashboardTheme theme;
  final String message;
  final String tooltip;
  final double fontSize;
  final int maxLines;
  final double iconSize;
  final double iconGap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Row(
        children: [
          Icon(Icons.info_outline, size: iconSize, color: theme.textSecondary),
          SizedBox(width: iconGap),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                message,
                key: pcStatsNoticeKey,
                maxLines: maxLines,
                overflow: TextOverflow.ellipsis,
                style: _pcStatsNoticeStyle(fontSize)
                    .copyWith(color: theme.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PcStatsMetricCard extends StatelessWidget {
  const _PcStatsMetricCard({
    required this.theme,
    required this.label,
    required this.name,
    required this.usage,
    required this.temp,
    required this.tempKind,
    required this.tempTooltip,
  });

  final DashboardTheme theme;
  final String label;
  final String? name;
  final double? usage;
  final double? temp;
  final String? tempKind;
  final String tempTooltip;

  String _percent(double? value) => value == null
      ? tr('widget.dms1e4_pc_stats.notAvailable', 'n/a')
      : '${value.round()}%';
  String _temperature(double? value) => value == null
      ? tr('widget.dms1e4_pc_stats.notAvailable', 'n/a')
      : '${value.round()} °C';

  TextStyle _labelStyle(double unit) => TextStyle(
    color: theme.accent,
    fontSize: unit * 0.72,
    height: 1.1,
    fontWeight: FontWeight.w800,
    letterSpacing: 0.4,
  );

  TextStyle _tempStyle(double unit, Color color) => TextStyle(
    color: color,
    fontSize: unit * 0.95,
    height: 1.1,
    fontWeight: FontWeight.w600,
  );

  TextStyle _valueStyle(double unit, Color color) => TextStyle(
    color: color,
    fontSize: unit * 1.45,
    height: 1.0,
    fontWeight: FontWeight.w800,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  TextStyle _nameStyle(double unit) => TextStyle(
    color: theme.textSecondary,
    fontSize: unit * 0.64,
    height: 1.15,
  );

  @override
  Widget build(BuildContext context) {
    final usageColor = pcStatsLevelColor(pcStatsUsageLevel(usage), theme);
    final tempColor = pcStatsLevelColor(
      pcStatsTempLevel(temp, tempKind: tempKind),
      theme,
    );
    final accent = usageColor == theme.textPrimary ? theme.accent : usageColor;
    final metricName = (name ?? '').trim();
    final tooltip = tr(
      'widget.dms1e4_pc_stats.metricSemantics',
      '{label}{name} · usage {usage} · {tempLabel} {temperature}',
      {
        'label': label,
        'name': metricName.isEmpty ? '' : ' · $metricName',
        'usage': _percent(usage),
        'tempLabel': tempTooltip,
        'temperature': _temperature(temp),
      },
    );
    return Semantics(
      label: tooltip,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: theme.wash(0.05),
          borderRadius: BorderRadius.circular(
            math.min(theme.cornerRadius, 16) * 0.6,
          ),
          border: Border.all(color: theme.wash(0.09)),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth <= 0 || constraints.maxHeight <= 0) {
              return const SizedBox.shrink();
            }
            final cardW = constraints.maxWidth;
            final cardH = constraints.maxHeight;
            final scale = _pcStatsTextScale(context);
            final padH = (math.min(cardW, cardH) * 0.05)
                .clamp(4.0, 12.0)
                .toDouble();
            final padV = (cardH * 0.04).clamp(1.5, 6.0).toDouble();
            final innerW = math.max(1.0, cardW - padH * 2);
            final innerH = math.max(1.0, cardH - padV * 2);
            final rowGap = (cardH * 0.03).clamp(1.5, 4.0).toDouble();
            final nameLines = innerH > innerW * 1.15 ? 2 : 1;

            final minUnit = <double>[
              _pcStatsMinTextPx / (0.72 * scale),
              _pcStatsMinTextPx / (0.95 * scale),
              _pcStatsMinValuePx / (1.45 * scale),
            ].reduce(math.max);
            final maxUnit = math.max(
              minUnit,
              (math.min(innerW, innerH) / 4.0).clamp(24.0, 48.0).toDouble(),
            );

            final labelText = label;
            final tempText = _temperature(temp);
            final valueText = _percent(usage);

            ({bool showName, double row1Height, double row2Height})? plan(
              double unit,
              bool allowName,
            ) {
              final labelSize = _pcStatsMeasure(
                context,
                labelText,
                _labelStyle(unit),
                maxWidth: double.infinity,
                maxLines: 1,
              );
              final tempSize = _pcStatsMeasure(
                context,
                tempText,
                _tempStyle(unit, tempColor),
                maxWidth: double.infinity,
                maxLines: 1,
              );
              final valueSize = _pcStatsMeasure(
                context,
                valueText,
                _valueStyle(unit, usageColor),
                maxWidth: double.infinity,
                maxLines: 1,
              );
              final gapPx = (unit * scale * 0.22).clamp(3.0, 12.0).toDouble();
              if (labelSize.width + gapPx + tempSize.width > innerW - 0.5) {
                return null;
              }
              final row1Base = math.max(labelSize.height, tempSize.height);
              var showName = false;
              var row1Height = row1Base;
              if (allowName) {
                final remaining =
                    innerW - labelSize.width - tempSize.width - gapPx * 2;
                if (remaining >= 36) {
                  final nameSize = _pcStatsMeasure(
                    context,
                    metricName,
                    _nameStyle(unit),
                    maxWidth: remaining,
                    maxLines: nameLines,
                  );
                  if (nameSize.width >= 24) {
                    showName = true;
                    row1Height = math.max(row1Height, nameSize.height);
                  }
                }
              }
              final minBar = math.max(12.0, innerW * 0.18);
              if (valueSize.width + gapPx + minBar > innerW - 0.5) {
                return null;
              }
              if (row1Height + rowGap + valueSize.height > innerH - 0.5) {
                return null;
              }
              return (
                showName: showName,
                row1Height: row1Height,
                row2Height: valueSize.height,
              );
            }

            var showNameAllowed = metricName.isNotEmpty;
            var selectedUnit = minUnit;
            var selectedPlan = plan(selectedUnit, showNameAllowed);
            if (selectedPlan == null && showNameAllowed) {
              showNameAllowed = false;
              selectedPlan = plan(selectedUnit, showNameAllowed);
            }
            if (selectedPlan == null) {
              // Supported tiles always fit at the readable floors; this guard
              // keeps pathological sub-tile constraints free of overflow.
              while (selectedPlan == null && selectedUnit > 4.0) {
                selectedUnit *= 0.88;
                selectedPlan = plan(selectedUnit, false);
              }
              showNameAllowed = false;
            }
            if (selectedPlan == null) return const SizedBox.shrink();
            selectedUnit = _pcStatsFitBase(
              minBase: selectedUnit,
              maxBase: math.max(selectedUnit, maxUnit),
              fits: (unit) => plan(unit, showNameAllowed) != null,
            );
            selectedPlan = plan(selectedUnit, showNameAllowed);
            if (selectedPlan == null) return const SizedBox.shrink();
            final layout = selectedPlan;
            final gapPx = (selectedUnit * scale * 0.22)
                .clamp(3.0, 12.0)
                .toDouble();
            final progressHeight = (selectedUnit * scale * 0.24)
                .clamp(3.0, 10.0)
                .toDouble();

            return Padding(
              padding: EdgeInsets.symmetric(horizontal: padH, vertical: padV),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: layout.row1Height,
                    child: Row(
                      children: [
                        Text(
                          labelText,
                          maxLines: 1,
                          softWrap: false,
                          style: _labelStyle(selectedUnit),
                        ),
                        if (layout.showName) ...[
                          SizedBox(width: gapPx),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                metricName,
                                maxLines: nameLines,
                                overflow: TextOverflow.ellipsis,
                                style: _nameStyle(selectedUnit),
                              ),
                            ),
                          ),
                          SizedBox(width: gapPx),
                        ] else
                          const Spacer(),
                        Text(
                          tempText,
                          maxLines: 1,
                          softWrap: false,
                          style: _tempStyle(selectedUnit, tempColor),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: rowGap),
                  SizedBox(
                    height: layout.row2Height,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Text(
                          valueText,
                          maxLines: 1,
                          softWrap: false,
                          style: _valueStyle(selectedUnit, usageColor),
                        ),
                        SizedBox(width: gapPx),
                        Expanded(
                          child: TileProgress(
                            theme: theme,
                            value: usage == null
                                ? 0.0
                                : (usage!.clamp(0.0, 100.0) / 100).toDouble(),
                            height: progressHeight,
                            colour: usage == null
                                ? theme.textSecondary.withValues(alpha: 0.3)
                                : accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

final pcStatsWidgetType = DashboardWidgetType(
  type: 'dms1e4_pc_stats',
  name: 'PC stats',
  description:
      'CPU and GPU usage and temperatures of a Windows PC on a home network '
      'over HTTPS. Install from https://github.com/dms1e4/PFMonitor: Windows '
      'service HomeCanvasPcStats, firewall rule for the panel IP only, '
      'optional third-party kernel driver PawnIO for CPU temp (separate, '
      'explicit consent, verified hash/version/signature; without it CPU temp '
      'n/a, cpu_temp_unavailable). Fits 2x2 up; 3x3 recommended.',
  glyph: '🖥️',
  category: WidgetCategory.homeLab,
  defaultWidth: 3,
  defaultHeight: 3,
  minWidth: 2,
  minHeight: 2,
  fitsItself: true,
  options: const [
    WidgetOption(
      key: 'address',
      label: 'Address',
      defaultValue: '',
      help:
          'HTTPS address of the PC stats host from '
          'https://github.com/dms1e4/PFMonitor, for example '
          'https://192.168.1.213:8765 (private IPv4, explicit port, no HTTP, '
          'path or query). The installer sets up the HomeCanvasPcStats '
          'Windows service and a firewall rule for the panel IP only; PawnIO '
          'is an optional third-party kernel driver for CPU temperature '
          '(separate, explicit consent, verified hash/version/signature; '
          'without it CPU temp shows n/a).',
    ),
    WidgetOption(
      key: 'name',
      label: 'Name',
      defaultValue: '',
      help:
          'Optional label shown on the tile instead of the PC name reported '
          'by the host. Recommended tile sizes: 3x3 (default), 3x2 or 4x3; '
          '2x2 minimum. Wide tiles show CPU and GPU side by side.',
    ),
    WidgetOption(
      key: 'refresh',
      label: 'Refresh every',
      kind: OptionKind.choice,
      defaultValue: '2',
      choices: {'2': '2 s', '3': '3 s', '5': '5 s', '10': '10 s'},
      help: 'How often to poll /v1/stats while the tile is visible (default 2 s).',
    ),
    WidgetOption(
      key: 'token',
      label: 'Token',
      kind: OptionKind.secret,
      defaultValue: '',
      help:
          'Optional bearer token from the PFMonitor installer '
          '(install.ps1 -GenerateToken) or wizard at '
          'https://github.com/dms1e4/PFMonitor. Rotate it with '
          'HomeCanvasPcStats.exe --rotate-token. HomeCanvas stores it '
          'unencrypted in its configuration.',
    ),
    WidgetOption(
      key: 'fingerprint',
      label: 'Certificate fingerprint (SHA-256)',
      defaultValue: '',
      help:
          'SHA-256 fingerprint of the PC server certificate shown by '
          'install.ps1 or the PFMonitor wizard at '
          'https://github.com/dms1e4/PFMonitor (64 hex characters; colons '
          'and spaces are allowed). The tile trusts only the PC certificate '
          'with this SHA-256 fingerprint; the installer sets up the Windows '
          'service, firewall rule and optional PawnIO kernel driver for CPU '
          'temperature.',
    ),
  ],
  preview: const [
    PreviewLine('PC stats', scale: 0.12, accent: true),
    PreviewLine('CPU  12%  ·  54 °C', scale: 0.10),
    PreviewLine('GPU  33%  ·  61 °C', scale: 0.10),
    PreviewLine('Updated now', scale: 0.085, muted: true),
  ],
  build: (context, w) => PcStatsTile(w: w),
);

/// Types registered by this add-on.
final widgetTypes = <DashboardWidgetType>[pcStatsWidgetType];
