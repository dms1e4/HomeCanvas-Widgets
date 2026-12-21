// Widget HomeCanvas "PC stats" (Fase 4, issue #21).
//
// Mostra utilizzo e temperatura di CPU e GPU di un PC Windows lette via HTTPS
// dall'host locale. Usa il client HTTP di HomeCanvas (timeout 2/4 s, redirect
// disabilitati), interroga solo quando il tile è visibile e conserva in
// memoria l'ultimo dato valido per indirizzo (cache LRU, 16 destinazioni).
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/tile_bits.dart';
import 'package:home_canvas/services/http_client.dart';
import 'package:home_canvas/widgets/pause_when_hidden.dart';
import 'package:home_canvas/widgets/shown_timers.dart';

import 'pc_stats_api.dart';

const String pcStatsType = 'dms1e4_pc_stats';
const Duration pcStatsConnectTimeout = Duration(seconds: 2);
const Duration pcStatsReceiveTimeout = Duration(seconds: 4);

/// Durata entro cui l'ultimo dato valido è considerato fresco.
const Duration pcStatsCacheFreshFor = Duration(seconds: 30);

/// Numero massimo di destinazioni conservate in memoria dalla cache LRU.
const int pcStatsCacheCapacity = 16;

/// Limite del testo ingrandito dal sistema/HomeCanvas dentro il tile: oltre
/// questa soglia il layout compatta i contenuti invece di ridurli o farli
/// uscire dal riquadro. Il valore predefinito del pannello è 1,0.
const double pcStatsMaxTextScale = 1.6;

const String pcStatsMissingAddressMessage =
    "Apri le impostazioni del tile e inserisci l'indirizzo HTTPS del PC "
    '(es. https://192.168.1.213:8765).';
const String pcStatsInvalidAddressMessage =
    'Indirizzo non valido: apri le impostazioni del tile e usa HTTPS con IP '
    'privato e porta (es. https://192.168.1.213:8765).';
const String pcStatsLoadingMessage = 'Lettura iniziale…';
const String pcStatsTlsErrorMessage =
    'Errore TLS/CA non attendibile: installa la CA del PC sul pannello con '
    'tools/install-panel-ca.sh.';
const String pcStatsUnauthorizedMessage =
    'Token errato o mancante (401): inseriscilo nelle impostazioni del tile o '
    'rigeneralo con --rotate-token.';
const String pcStatsUnsupportedSchemaMessage =
    'Schema non supportato: aggiorna host e widget all\'ultima versione.';
const String pcStatsInvalidResponseMessage =
    'Risposta non valida: verifica l\'indirizzo dell\'host e la sua versione.';
const String pcStatsTimeoutMessage =
    'Timeout: verifica che il PC sia acceso e collegato alla stessa rete.';
const String pcStatsUnreachableMessage =
    'Host non raggiungibile: controlla PC acceso, indirizzo e regola firewall.';
const String pcStatsVerifyConnectionLabel = 'Verifica connessione';
const String pcStatsVerifyingMessage = 'Verifica connessione…';
const String pcStatsCpuTempUnavailableNote =
    'cpu_temp_unavailable · temperatura CPU n/d (PawnIO/ACL non disponibile).';
const String pcStatsCpuTempUnavailableTooltip =
    'Temperatura CPU non disponibile (cpu_temp_unavailable): installa PawnIO '
    'e verifica l\'ACL con install.ps1 -Verify.';

String pcStatsHttpErrorMessage(int? status) =>
    'Risposta inattesa (HTTP ${status ?? '?'}): controlla indirizzo e versione '
    'dell\'host.';

String pcStatsConnectionOkMessage(PcStatsHealth health) =>
    'Connessione OK · host ${health.version}';

/// Chiave del blocco metriche, per i test dell'attenuazione dei dati vecchi.
const Key pcStatsMetricsKey = Key('pc_stats_metrics');
const Key pcStatsErrorKey = Key('pc_stats_error');
const Key pcStatsNoticeKey = Key('pc_stats_notice');
const Key pcStatsVerifyKey = Key('pc_stats_verify');
const Key pcStatsVerifyResultKey = Key('pc_stats_verify_result');

/// Errore di configurazione del widget (indirizzo mancante o non valido).
class PcStatsConfigurationException implements Exception {
  const PcStatsConfigurationException(this.message, {this.missing = false});
  const PcStatsConfigurationException.missing([
    this.message = pcStatsMissingAddressMessage,
  ]) : missing = true;
  const PcStatsConfigurationException.invalid([
    this.message = pcStatsInvalidAddressMessage,
  ]) : missing = false;

  final String message;
  final bool missing;

  @override
  String toString() => 'PcStatsConfigurationException: $message';
}

/// Risposta HTTP con stato diverso da 200.
class PcStatsHttpException implements Exception {
  const PcStatsHttpException(this.statusCode);

  final int? statusCode;

  @override
  String toString() => 'PcStatsHttpException: HTTP $statusCode';
}

/// Errore TLS: certificato non attendibile, CA sconosciuta o SAN errato.
class PcStatsTlsException implements Exception {
  const PcStatsTlsException();

  @override
  String toString() => 'Errore TLS';
}

/// Timeout di connessione o di risposta.
class PcStatsTimeoutException implements Exception {
  const PcStatsTimeoutException();

  @override
  String toString() => 'Timeout';
}

/// Host spento, rete assente o connessione rifiutata.
class PcStatsUnreachableException implements Exception {
  const PcStatsUnreachableException();

  @override
  String toString() => 'Host non raggiungibile';
}

/// Ultimo dato valido conservato per una destinazione.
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

/// Cache in memoria delle ultime risposte valide, con limite LRU.
///
/// La chiave è la sola destinazione normalizzata (schema, IP privato e porta):
/// il token non viene mai conservato né usato come chiave. Un errore non
/// scrive in cache, così l'ultimo dato valido resta disponibile.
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

  /// Legge la voce e la rende la più recente (accesso LRU).
  PcStatsCacheEntry? read(Uri destination) {
    final key = _key(destination);
    final entry = _entries.remove(key);
    if (entry == null) return null;
    _entries[key] = entry;
    return entry;
  }

  /// Guarda la voce senza alterare l'ordine LRU.
  PcStatsCacheEntry? peek(Uri destination) => _entries[_key(destination)];

  /// Salva l'ultimo dato valido, rendendolo la voce più recente.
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

/// Cache condivisa tra i tile del pannello.
final PcStatsCache pcStatsCache = PcStatsCache();

/// Esito classificato di un errore mostrato dal widget.
enum PcStatsErrorKind {
  configurationMissing,
  configurationInvalid,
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

/// Classifica un errore di fetch/parsing in uno stato distinto del widget.
PcStatsError pcStatsErrorFor(Object error) {
  if (error is PcStatsConfigurationException) {
    return PcStatsError(
      error.missing
          ? PcStatsErrorKind.configurationMissing
          : PcStatsErrorKind.configurationInvalid,
      error.message,
    );
  }
  if (error is PcStatsTlsException) {
    return const PcStatsError(PcStatsErrorKind.tls, pcStatsTlsErrorMessage);
  }
  if (error is PcStatsTimeoutException) {
    return const PcStatsError(PcStatsErrorKind.timeout, pcStatsTimeoutMessage);
  }
  if (error is PcStatsUnreachableException) {
    return const PcStatsError(
      PcStatsErrorKind.unreachable,
      pcStatsUnreachableMessage,
    );
  }
  if (error is PcStatsHttpException) {
    if (error.statusCode == 401) {
      return const PcStatsError(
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
    return const PcStatsError(
      PcStatsErrorKind.unsupportedSchema,
      pcStatsUnsupportedSchemaMessage,
    );
  }
  if (error is PcStatsFormatException) {
    return const PcStatsError(
      PcStatsErrorKind.invalidResponse,
      pcStatsInvalidResponseMessage,
    );
  }
  if (error is DioException) {
    final status = error.response?.statusCode;
    if (status != null) return pcStatsErrorFor(PcStatsHttpException(status));
    if (error.type == DioExceptionType.badCertificate ||
        _isTlsFailure(error.error)) {
      return const PcStatsError(PcStatsErrorKind.tls, pcStatsTlsErrorMessage);
    }
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.sendTimeout) {
      return const PcStatsError(
        PcStatsErrorKind.timeout,
        pcStatsTimeoutMessage,
      );
    }
    return const PcStatsError(
      PcStatsErrorKind.unreachable,
      pcStatsUnreachableMessage,
    );
  }
  return const PcStatsError(
    PcStatsErrorKind.unreachable,
    pcStatsUnreachableMessage,
  );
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
  // RFC1918 più loopback (usato dai test locali e dal fake host).
  return first == 10 ||
      (first == 172 && second >= 16 && second <= 31) ||
      (first == 192 && second == 168) ||
      first == 127;
}

/// Valida e normalizza l'indirizzo HTTPS dell'host.
///
/// Accetta solo HTTPS, IPv4 privato (RFC1918 o loopback), porta esplicita
/// valida e nessuna credenziale, query, frammento o percorso. Ritorna `null`
/// se manca o non è valido.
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

/// Client HTTP del widget: usa il client di HomeCanvas con i timeout del
/// contratto e i redirect disabilitati.
Dio pcStatsHttpClient() => httpClient(
  connect: pcStatsConnectTimeout,
  receive: pcStatsReceiveTimeout,
  followRedirects: false,
);

/// Client con adapter personalizzato, per i test del livello HTTP.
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

/// Legge un endpoint fisso (`/v1/stats` o `/v1/health`) dall'host
/// configurato, con gli stessi timeout, redirect disabilitati e Bearer
/// opzionale. Non include mai il token nei messaggi di errore.
Future<String> _fetchPcStatsBody(
  DashboardWidgetContext w,
  String path, {
  Dio? dio,
}) async {
  final rawAddress = w.option<String>('address', '').trim();
  if (rawAddress.isEmpty) {
    throw const PcStatsConfigurationException.missing();
  }
  final base = parsePcStatsAddress(rawAddress);
  if (base == null) {
    throw const PcStatsConfigurationException.invalid();
  }
  final token = w.option<String>('token', '').trim();
  final client = dio ?? pcStatsHttpClient();
  try {
    final Response<dynamic> response;
    try {
      response = await client.get<dynamic>(
        base.replace(path: path).toString(),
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

/// Legge `GET /v1/stats` dall'host configurato e analizza la risposta.
Future<PcStatsSnapshot> fetchPcStats(
  DashboardWidgetContext w, {
  Dio? dio,
}) async {
  final body = await _fetchPcStatsBody(w, '/v1/stats', dio: dio);
  return PcStatsSnapshot.parse(body);
}

/// Legge `GET /v1/health` dall'host configurato: verifica esplicita di
/// raggiungibilità, TLS e autenticazione senza campionare i sensori.
Future<PcStatsHealth> fetchPcStatsHealth(
  DashboardWidgetContext w, {
  Dio? dio,
}) async {
  final body = await _fetchPcStatsBody(w, '/v1/health', dio: dio);
  return PcStatsHealth.parse(body);
}

/// Formatta l'età del dato in italiano, senza presentarlo come aggiornato
/// quando è vecchio.
String formatPcStatsAge(Duration age) {
  final safe = age.isNegative ? Duration.zero : age;
  if (safe.inSeconds < 1) return 'ora';
  if (safe.inSeconds < 60) return '${safe.inSeconds} s fa';
  if (safe.inMinutes < 60) return '${safe.inMinutes} min fa';
  if (safe.inHours < 24) return '${safe.inHours} h fa';
  return '${safe.inDays} g fa';
}

String pcStatsAgeLabel(Duration age, {required bool stale}) => stale
    ? 'Ultimo dato: ${formatPcStatsAge(age)}'
    : 'Aggiornato ${formatPcStatsAge(age)}';

enum PcStatsLevel { normal, warn, critical }

PcStatsLevel pcStatsUsageLevel(double? usage) {
  if (usage == null) return PcStatsLevel.normal;
  if (usage >= 90) return PcStatsLevel.critical;
  if (usage >= 70) return PcStatsLevel.warn;
  return PcStatsLevel.normal;
}

/// Soglie distinte per temperatura core e hotspot: non sono intercambiabili.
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

/// Tile del widget: polling solo da visibile, cache LRU e stati distinti.
class PcStatsTile extends StatefulWidget {
  const PcStatsTile({
    super.key,
    required this.w,
    this.fetcher,
    this.healthFetcher,
    this.cache,
    this.clock,
  });

  final DashboardWidgetContext w;

  /// Sorgente dei dati sostituibile nei test (default: [fetchPcStats]).
  final Future<PcStatsSnapshot> Function(DashboardWidgetContext w)? fetcher;

  /// Verifica di connessione sostituibile nei test (default:
  /// [fetchPcStatsHealth]); parte solo quando l'utente tocca il controllo.
  final Future<PcStatsHealth> Function(DashboardWidgetContext w)? healthFetcher;

  /// Cache sostituibile nei test (default: [pcStatsCache]).
  final PcStatsCache? cache;

  /// Orologio sostituibile nei test per l'età e la scadenza dei dati.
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

  PcStatsCache get _cache => widget.cache ?? pcStatsCache;
  DateTime _now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _loadCacheForCurrentAddress();
    // Nessuna richiesta in build: il primo fetch parte dopo il primo frame.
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

    if (destinationChanged) {
      _requestId++;
      _inFlight = false;
      _resetHealthCheck();
      _loadCacheForCurrentAddress();
      _scheduleRefresh();
    } else if (tokenChanged) {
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

  /// Annulla una verifica di connessione in corso o il suo esito: il
  /// controllo manuale è indipendente dal polling e non tocca la cache.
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
    final id = ++_healthRequestId;
    setState(() {
      _checkingHealth = true;
      _health = null;
      _healthError = null;
    });
    final fetcher = widget.healthFetcher ?? fetchPcStatsHealth;
    try {
      final health = await fetcher(widget.w);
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
    if (_inFlight) return;

    final id = ++_requestId;
    _inFlight = true;
    final fetcher = widget.fetcher ?? fetchPcStats;
    try {
      final snapshot = await fetcher(widget.w);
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
    _healthRequestId++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.w.theme;
    final rawAddress = _optionAddress(widget.w);
    final address = parsePcStatsAddress(rawAddress);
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
        : (stats != null && stats.host.isNotEmpty ? stats.host : 'PC stats');

    if (stats == null) {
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
            label: 'CPU',
            name: stats.cpu.name,
            usage: stats.cpu.usage,
            temp: stats.cpu.temp,
            tempKind: 'core',
            tempTooltip:
                stats.cpu.temp == null &&
                    stats.hasIssue(pcStatsIssueCpuTempUnavailable)
                ? pcStatsCpuTempUnavailableTooltip
                : 'Temperatura CPU',
          );
          final gpuCard = _PcStatsMetricCard(
            theme: theme,
            label: 'GPU',
            name: stats.gpu.name,
            usage: stats.gpu.usage,
            temp: stats.gpu.temp,
            tempKind: stats.gpu.tempKind,
            tempTooltip: stats.gpu.tempKind == 'hotspot'
                ? 'Temperatura GPU (hotspot)'
                : 'Temperatura GPU (core)',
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
    required this.plan,
  });

  final DashboardTheme theme;
  final String? error;
  final String? note;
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
    required this.fontSize,
    required this.maxLines,
    required this.iconSize,
    required this.iconGap,
  });

  final DashboardTheme theme;
  final String message;
  final double fontSize;
  final int maxLines;
  final double iconSize;
  final double iconGap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: pcStatsCpuTempUnavailableTooltip,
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

  String _percent(double? value) => value == null ? 'n/d' : '${value.round()}%';
  String _temperature(double? value) =>
      value == null ? 'n/d' : '${value.round()} °C';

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
    final tooltip =
        '$label'
        '${metricName.isNotEmpty ? ' · $metricName' : ''}'
        ' · utilizzo ${_percent(usage)}'
        ' · $tempTooltip ${_temperature(temp)}';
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
      'CPU and GPU usage and temperatures of a Windows PC on your home '
      'network. Fits any tile from 2x2 up; 3x3 recommended.',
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
          "HTTPS address of the PC stats host, set in the tile's settings: "
          'private IPv4 and explicit port, for example '
          'https://192.168.1.213:8765 (no HTTP, path or query).',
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
          'Optional bearer token, needed only if the host requires one '
          '(install.ps1 -GenerateToken). Regenerate it with '
          'HomeCanvasPcStats.exe --rotate-token. HomeCanvas stores it '
          'unencrypted in its configuration.',
    ),
  ],
  preview: const [
    PreviewLine('PC stats', scale: 0.12, accent: true),
    PreviewLine('CPU  12%  ·  54 °C', scale: 0.19),
    PreviewLine('GPU  33%  ·  61 °C', scale: 0.19),
    PreviewLine('Aggiornato ora', scale: 0.085, muted: true),
  ],
  build: (context, w) => PcStatsTile(w: w),
);

/// Tipi registrati da questo add-on.
final widgetTypes = <DashboardWidgetType>[pcStatsWidgetType];
