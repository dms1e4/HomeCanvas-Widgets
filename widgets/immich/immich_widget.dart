import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:home_canvas/models/immich_models.dart';
import 'package:home_canvas/screens/setup_screen.dart';
import 'package:home_canvas/services/immich_service.dart';
import 'package:home_canvas/services/retry_schedule.dart';
import 'package:home_canvas/widgets/remote_image.dart';
import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/tile_bits.dart';
import 'package:home_canvas/widgets/pause_when_hidden.dart';
import 'package:home_canvas/l10n/l10n.dart';

/// Photos from Immich, either at random from the whole library or from one
/// album.
///
/// Its own widget rather than a corner of the slideshow: on a dashboard this
/// sits alongside the clock and the weather, and wants to change on a slow
/// timer rather than run as a show of its own.
class DashboardImmichWidget extends StatefulWidget {
  const DashboardImmichWidget({super.key, required this.w});

  final DashboardWidgetContext w;

  @override
  State<DashboardImmichWidget> createState() => _DashboardImmichWidgetState();
}

class _DashboardImmichWidgetState extends State<DashboardImmichWidget>
    with PauseWhenHidden {
  final _rng = Random();

  List<Asset> _pool = const [];
  int _index = 0;
  Timer? _timer;
  Timer? _retryTimer;
  bool _loading = true;
  String? _error;

  /// Keeps asking while there is nothing to show. The panel starts before the
  /// network is up, so the first fetch usually fails; without this the tile
  /// said "could not reach Immich" until something else rebuilt it.
  final RetrySchedule _retry = RetrySchedule(
    settled: const Duration(minutes: 10),
  );

  /// What the pool was fetched for. A changed source means the pool is stale
  /// however recently it was filled.
  String _fetchedFor = '';

  String get _source => widget.w.option('source', 'random');
  String get _albumId => widget.w.option('albumId', '');
  int get _everySeconds => widget.w.option('everySeconds', 60);

  String get _sourceKey => '$_source/$_albumId';

  late final ImmichService _immich = context.read<ImmichService>();

  /// Whether the panel has an Immich to ask. The dashboard needs none, so a
  /// panel may well have none yet: then nothing is asked, and nothing
  /// retried, until one is connected.
  bool get _connected => _immich.config.isConfigured;
  bool _wasConnected = false;

  @override
  void initState() {
    super.initState();
    // Connected later, from Settings or the tile's own button: loads then,
    // without a restart.
    _immich.config.addListener(_connectionChanged);
    _wasConnected = _connected;
    if (_connected) _start();
  }

  void _start() {
    unawaited(_load());
    _restartTimer();
  }

  void _connectionChanged() {
    if (!mounted || _connected == _wasConnected) return;
    _wasConnected = _connected;
    if (_connected) {
      _retry.reset();
      _start();
      return;
    }
    _timer?.cancel();
    _retryTimer?.cancel();
    setState(() {
      _pool = const [];
      _loading = true;
      _error = null;
    });
  }

  @override
  void didUpdateWidget(covariant DashboardImmichWidget old) {
    super.didUpdateWidget(old);
    // The editor can change the album or the interval under us.
    if (_sourceKey != _fetchedFor) unawaited(_load());
    _restartTimer();
  }

  @override
  void dispose() {
    _immich.config.removeListener(_connectionChanged);
    _timer?.cancel();
    _retryTimer?.cancel();
    super.dispose();
  }

  /// Books another attempt when the tile has no photo yet.
  ///
  /// Only while empty: once there is a photo on screen, a later failure is not
  /// worth retrying hard for — the picture is still there and the ordinary
  /// change timer will come round again.
  void _scheduleRetry() {
    _retryTimer?.cancel();
    if (_pool.isNotEmpty) return;
    _retryTimer = Timer(_retry.next(hasContent: false), () {
      if (mounted) unawaited(_load());
    });
  }

  void _restartTimer() {
    _timer?.cancel();
    final seconds = _everySeconds;
    if (seconds <= 0 || !_connected) return;
    _timer = Timer.periodic(Duration(seconds: seconds), (_) {
      if (shown) _advance();
    });
  }

  Future<void> _load() async {
    if (!_connected) return;
    final key = _sourceKey;
    _fetchedFor = key;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final immich = _immich;
      final assets = _source == 'album' && _albumId.isNotEmpty
          ? await immich.getAlbumAssets(_albumId)
          : await immich.getRandomAssets(count: 24);
      if (!mounted || _sourceKey != key) return;
      // Stills only. A video's poster frame would work, but the tile has no
      // way to play it and a frozen frame reads as a broken photo.
      final images = assets.where((a) => a.type == AssetType.image).toList();
      setState(() {
        _pool = images;
        _index = images.isEmpty ? 0 : _rng.nextInt(images.length);
        _loading = false;
      });
      // An empty album is not a network failure, but it is still nothing to
      // show, so it is worth looking again — someone may be adding photos.
      _scheduleRetry();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
      _scheduleRetry();
    }
  }

  void _advance() {
    if (!mounted) return;
    if (_pool.length < 2) {
      // A random pool is worth refilling — the same twenty-four photos
      // forever is not really random. An album is not: it is the album.
      if (_source != 'album') unawaited(_load());
      return;
    }
    setState(() => _index = (_index + 1) % _pool.length);
    // Near the end of a random pool, quietly fetch another.
    if (_source != 'album' && _index == _pool.length - 1) {
      unawaited(_load());
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.w.theme;
    final fit = widget.w.option('fill', true) ? BoxFit.cover : BoxFit.contain;
    final showCaption = widget.w.option('caption', false);

    if (!_connected) return _NotConnected(theme: t);

    if (_loading && _pool.isEmpty) {
      return Center(
        child: SizedBox(
          width: 28,
          height: 28,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: t.textSecondary,
          ),
        ),
      );
    }

    if (_error != null && _pool.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              tr('widget.immich.waitingForImmich', 'Waiting for Immich…'),
              textAlign: TextAlign.center,
              style: TextStyle(color: t.textSecondary, fontSize: 15),
            ),
            const SizedBox(height: 4),
            // Says it is still trying rather than presenting a dead end. At
            // boot this is usually a network that is seconds away.
            Text(
              _retry.failures > 3
                  ? tr('widget.immich.stillTrying', 'still trying')
                  : 'connecting',
              style: TextStyle(color: t.textSecondary, fontSize: 12),
            ),
          ],
        ),
      );
    }

    if (_pool.isEmpty) {
      return Center(
        child: Text(
          _source == 'album' && _albumId.isEmpty
              ? tr(
                  'widget.immich.pickAnAlbumInThe',
                  'Pick an album in the widget settings',
                )
              : tr('widget.immich.noPhotosToShow', 'No photos to show'),
          textAlign: TextAlign.center,
          style: TextStyle(color: t.textSecondary, fontSize: 14),
        ),
      );
    }

    final asset = _pool[_index];
    // ImmichService is itself the x-api-key MediaSource, which is what normal
    // browsing uses; the Locked Folder's session-token one is deliberately not
    // reachable from a dashboard tile.
    final media = context.read<ImmichService>();

    return GestureDetector(
      // Tap for the next photo, so the tile is not only a timer.
      onTap: _advance,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Keyed by asset so a change cross-fades rather than swapping the
          // image inside one element, which flickers.
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 600),
            child: RemoteImage(
              key: ValueKey(asset.id),
              url: media.previewUrl(asset.id),
              fallbackUrl: media.originalUrl(asset.id),
              headers: media.authHeaders,
              fit: fit,
            ),
          ),
          if (showCaption && (asset.fileName ?? '').isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.65),
                    ],
                  ),
                ),
                child: Text(
                  asset.fileName ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// What the tile shows on a panel with no Immich, asking nothing of it
/// meanwhile. The words are the albums tile's, so every language has them;
/// a tile with room for it offers the way to connect one too.
class _NotConnected extends StatelessWidget {
  const _NotConnected({required this.theme});

  final DashboardTheme theme;

  @override
  Widget build(BuildContext context) {
    final t = theme;
    final tileFont = DefaultTextStyle.of(context).style;
    return LayoutBuilder(
      builder: (context, c) {
        // The help and a button want about a two-by-two tile; a smaller one
        // has the words alone.
        final roomy = c.maxWidth >= 240 && c.maxHeight >= 190;
        final width = (c.maxWidth - 16).clamp(40.0, roomy ? 320.0 : 260.0);
        Text words(String s, double size, Color colour, [FontWeight? weight]) =>
            Text(
              tileCased(t, s),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colour,
                fontSize: size,
                fontWeight: weight,
                height: 1.3,
                letterSpacing: t.isLcars ? 0.8 : null,
              ),
            );
        final notConnected = tr(
          'widget.immich_albums.notConnected',
          'Not connected to Immich',
        );
        return Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(
              width: width,
              child: !roomy
                  ? words(notConnected, 15, t.textSecondary)
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.link_off_rounded,
                          size: 30,
                          color: t.textSecondary,
                        ),
                        const SizedBox(height: 10),
                        words(notConnected, 18, t.textPrimary, FontWeight.w600),
                        const SizedBox(height: 6),
                        words(
                          tr(
                            'widget.immich_albums.connectHow',
                            'Give the panel your Immich server’s address and an API key.',
                          ),
                          13,
                          t.textSecondary,
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          // The same screen as Settings opens. Once it has
                          // been set, the tile hears of it and loads.
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<bool>(
                              builder: (_) => const SetupScreen(),
                            ),
                          ),
                          icon: const Icon(Icons.link_rounded, size: 20),
                          label: Text(
                            tileCased(
                              t,
                              tr(
                                'widget.immich_albums.connect',
                                'Connect to Immich',
                              ),
                            ),
                          ),
                          style: FilledButton.styleFrom(
                            backgroundColor: t.accent,
                            foregroundColor: t.onAccent,
                            shape: t.isLcars
                                ? const RoundedRectangleBorder()
                                : const StadiumBorder(),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 14,
                            ),
                            // In the tile's own lettering: a button
                            // otherwise takes the app's.
                            textStyle: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              fontFamily: tileFont.fontFamily,
                              fontFamilyFallback: tileFont.fontFamilyFallback,
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}

final immichWidgetType = DashboardWidgetType(
  type: 'immich',
  category: WidgetCategory.photosAndMedia,
  name: 'Photo',
  description:
      'A photo from your Immich server — at random from the whole library, or '
      'from one album. Changes on a timer, and on a tap.',
  glyph: '🖼️',
  defaultWidth: 4,
  defaultHeight: 3,
  minWidth: 1,
  minHeight: 1,
  options: const [
    WidgetOption(
      key: 'source',
      label: 'Photos from',
      kind: OptionKind.choice,
      defaultValue: 'random',
      choices: {'random': 'Anywhere in the library', 'album': 'One album'},
    ),
    WidgetOption(
      key: 'albumId',
      label: 'Album',
      kind: OptionKind.choice,
      defaultValue: '',
      // Filled by the kiosk: which albums exist is the server's business.
      choicesFrom: 'albums',
      help: 'Only used when the source above is set to one album.',
    ),
    WidgetOption(
      key: 'everySeconds',
      label: 'Change every (seconds)',
      kind: OptionKind.number,
      defaultValue: 60,
      help: '0 to hold one photo until tapped.',
    ),
    WidgetOption(
      key: 'fill',
      label: 'Fill the tile',
      kind: OptionKind.boolean,
      defaultValue: true,
      help: 'Off fits the whole photo inside the tile instead, letterboxed.',
    ),
    WidgetOption(
      key: 'caption',
      label: 'Show the file name',
      kind: OptionKind.boolean,
      defaultValue: false,
    ),
  ],
  preview: const [
    PreviewLine('🖼', scale: 0.42, centre: true),
    PreviewLine('Photo', scale: 0.10, muted: true, centre: true),
  ],
  build: (context, w) => DashboardImmichWidget(w: w),
);

/// What this add-on brings: the panel registers each of these.
final widgetTypes = <DashboardWidgetType>[immichWidgetType];
