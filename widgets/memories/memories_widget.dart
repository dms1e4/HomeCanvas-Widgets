import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:home_canvas/models/immich_models.dart';
import 'package:home_canvas/screens/setup_screen.dart';
import 'package:home_canvas/services/immich_service.dart';
import 'package:home_canvas/services/retry_schedule.dart';
import 'package:home_canvas/widgets/remote_image.dart';
import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/fit_canvas.dart';
import 'package:home_canvas/dashboard/widgets/tile_bits.dart';
import 'package:home_canvas/look.dart';
import 'package:home_canvas/widgets/pause_when_hidden.dart';
import 'package:home_canvas/l10n/dates.dart';
import 'package:home_canvas/l10n/l10n.dart';

/// Your photos from this date in past years, from Immich's own memories.
///
/// A slow slideshow with how long ago and where. On a day with no memories
/// it can fall back to photos from the whole library, so the tile is never
/// just a message.
class MemoriesWidget extends StatefulWidget {
  const MemoriesWidget({super.key, required this.w});

  final DashboardWidgetContext w;

  @override
  State<MemoriesWidget> createState() => _MemoriesWidgetState();
}

class _Shown {
  const _Shown(this.asset, this.year);
  final Asset asset;

  /// The year it is a memory of; null for a fallback photo.
  final int? year;
}

class _MemoriesWidgetState extends State<MemoriesWidget> with PauseWhenHidden {
  List<_Shown> _photos = const [];
  int _index = 0;
  bool _loading = true;
  String? _error;
  DateTime? _loadedFor;
  Timer? _timer;
  Timer? _retryTimer;
  final Map<String, String?> _places = {};
  final RetrySchedule _retry = RetrySchedule(
    settled: const Duration(minutes: 30),
  );

  // A choice, so the editor saves it as text.
  int get _everySeconds =>
      int.tryParse('${widget.w.config.options['everySeconds'] ?? 15}') ?? 15;
  bool get _fallback => widget.w.option('fallback', true);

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
      _photos = const [];
      _index = 0;
      _loading = true;
      _error = null;
    });
  }

  @override
  void didUpdateWidget(covariant MemoriesWidget old) {
    super.didUpdateWidget(old);
    _restartTimer();
  }

  @override
  void dispose() {
    _immich.config.removeListener(_connectionChanged);
    _timer?.cancel();
    _retryTimer?.cancel();
    super.dispose();
  }

  void _restartTimer() {
    _timer?.cancel();
    final s = _everySeconds;
    if (s <= 0 || !_connected) return;
    _timer = Timer.periodic(Duration(seconds: s), (_) {
      if (shown) _step(1);
    });
  }

  static DateTime _today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  Future<void> _load() async {
    if (!_connected) return;
    final day = _today();
    _loadedFor = day;
    try {
      final immich = _immich;
      var photos = [
        for (final m in await immich.getMemories(day)) _Shown(m.asset, m.year),
      ];
      if (photos.isEmpty && _fallback) {
        photos = [
          for (final a in await immich.getRandomAssets(count: 12))
            _Shown(a, null),
        ];
      }
      if (!mounted) return;
      setState(() {
        _photos = photos;
        _index = 0;
        _loading = false;
        _error = null;
      });
      unawaited(_lookUpPlace());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
      _retryTimer?.cancel();
      _retryTimer = Timer(_retry.next(hasContent: false), () {
        if (mounted) unawaited(_load());
      });
    }
  }

  void _step(int by) {
    if (!mounted) return;
    // A new day brings new memories.
    if (_loadedFor != _today()) {
      unawaited(_load());
      return;
    }
    if (_photos.length < 2) return;
    setState(() => _index = (_index + by) % _photos.length);
    unawaited(_lookUpPlace());
  }

  Future<void> _lookUpPlace() async {
    if (_photos.isEmpty || !_connected) return;
    final id = _photos[_index].asset.id;
    if (_places.containsKey(id)) return;
    final place = await _immich.placeOf(id);
    if (mounted) setState(() => _places[id] = place);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.w.theme;
    if (!_connected) return _NotConnected(theme: t);
    if (_loading && _photos.isEmpty) {
      return Center(
        child: SizedBox.square(
          dimension: 28,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: t.textSecondary,
          ),
        ),
      );
    }
    if (_photos.isEmpty) {
      return TileMessage(
        _error != null
            ? tr('widget.memories.waitingForImmich', 'Waiting for Immich…')
            : tr('widget.memories.noMemoriesToday', 'No memories today'),
        theme: t,
      );
    }
    final shown = _photos[_index];
    final media = context.read<ImmichService>();
    final now = DateTime.now();
    final taken = shown.asset.taken;
    final years = shown.year == null ? null : now.year - shown.year!;
    final place = _places[shown.asset.id];
    final headline = years == null
        ? tr('widget.memories.fromYourLibrary', 'From your library')
        : years == 1
        ? tr('widget.memories.aYearAgo', 'A year ago')
        : tr('widget.memories.yearsAgo', '{years} years ago', {'years': years});
    final detail = [if (taken != null) fullDate(taken), ?place].join(' · ');

    return GestureDetector(
      onTap: () => _step(1),
      onHorizontalDragEnd: (d) => _step((d.primaryVelocity ?? 0) > 0 ? -1 : 1),
      child: LayoutBuilder(
        builder: (context, c) {
          return ClipRRect(
            // Square on a console, as its blocks are.
            borderRadius: BorderRadius.circular(context.look.isLcars ? 0 : 12),
            child: Stack(
              fit: StackFit.expand,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 700),
                  // Filling, not centred: the default layout hands the photo loose
                  // constraints, and it sat at its own small size mid-tile.
                  layoutBuilder: (current, previous) => Stack(
                    fit: StackFit.expand,
                    children: [...previous, ?current],
                  ),
                  child: RemoteImage(
                    key: ValueKey(shown.asset.id),
                    url: media.previewUrl(shown.asset.id),
                    fallbackUrl: media.originalUrl(shown.asset.id),
                    headers: media.authHeaders,
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: c.maxHeight * 0.42,
                  child: const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Color(0xB8000000)],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: c.maxHeight * 0.34,
                  child: FitCanvas(
                    designHeight: 70,
                    maxScale: 3,
                    builder: (context, size) => Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            headline,
                            maxLines: 1,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              height: 1.1,
                              shadows: [Shadow(blurRadius: 8)],
                            ),
                          ),
                          if (detail.isNotEmpty)
                            Text(
                              detail,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xDDFFFFFF),
                                fontSize: 11,
                              ),
                            ),
                          if (_photos.length > 1) ...[
                            const SizedBox(height: 6),
                            _Dots(count: _photos.length, current: _index),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.current});

  final int count;
  final int current;

  @override
  Widget build(BuildContext context) {
    // Past a dozen, dots stop meaning anything; a count says it better.
    if (count > 12) {
      return Text(
        '${current + 1} of $count',
        style: const TextStyle(color: Color(0xAAFFFFFF), fontSize: 9),
      );
    }
    return Row(
      children: [
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            margin: const EdgeInsets.only(right: 3),
            width: i == current ? 12 : 4,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: i == current ? 1 : 0.45),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
      ],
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

final memoriesWidgetType = DashboardWidgetType(
  type: 'memories',
  category: WidgetCategory.photosAndMedia,
  name: 'On this day',
  description:
      'Your photos from this date in past years, from Immich’s '
      'memories, with how long ago and where. Tap or swipe for the next.',
  glyph: '📸',
  defaultWidth: 4,
  defaultHeight: 6,
  minWidth: 2,
  minHeight: 2,
  fitsItself: true,
  options: const [
    WidgetOption(
      key: 'everySeconds',
      label: 'Change photo every',
      kind: OptionKind.choice,
      defaultValue: '15',
      choices: {
        '8': '8 seconds',
        '15': '15 seconds',
        '30': '30 seconds',
        '60': 'A minute',
        '0': 'Only when tapped',
      },
    ),
    WidgetOption(
      key: 'fallback',
      label: 'Show other photos on days without memories',
      kind: OptionKind.boolean,
      defaultValue: true,
    ),
  ],
  preview: const [
    PreviewLine('📸', scale: 0.3, centre: true),
    PreviewLine('3 years ago', scale: 0.12, centre: true),
    PreviewLine('24 September 2023', scale: 0.08, muted: true, centre: true),
  ],
  build: (context, w) => MemoriesWidget(w: w),
);

/// What this add-on brings: the panel registers each of these.
final widgetTypes = <DashboardWidgetType>[memoriesWidgetType];
