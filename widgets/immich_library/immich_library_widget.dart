import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:home_canvas/screens/setup_screen.dart';
import 'package:home_canvas/services/immich_service.dart';
import 'package:home_canvas/services/system_stats.dart' show shortSize;
import 'package:home_canvas/widgets/remote_image.dart';
import 'package:home_canvas/widgets/pause_when_hidden.dart';
import 'package:home_canvas/widgets/shown_timers.dart';
import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/fit_canvas.dart';
import 'package:home_canvas/dashboard/widgets/tile_bits.dart';
import 'package:home_canvas/look.dart';
import 'package:home_canvas/l10n/l10n.dart';

/// The Immich library in numbers — photos, videos, how much space, what has
/// arrived lately — over a strip of the newest photos.
class ImmichLibraryWidget extends StatefulWidget {
  const ImmichLibraryWidget({super.key, required this.w});

  final DashboardWidgetContext w;

  /// The last figures, kept between tiles and page flips — the numbers move
  /// slowly. Settable so tests can show figures without asking Immich.
  @visibleForTesting
  static LibraryStats? last;

  /// Off stops it asking Immich at all, for tests.
  @visibleForTesting
  static bool fetch = true;

  @override
  State<ImmichLibraryWidget> createState() => _ImmichLibraryWidgetState();
}

class _ImmichLibraryWidgetState extends State<ImmichLibraryWidget>
    with PauseWhenHidden, ShownTimers {
  LibraryStats? _stats = ImmichLibraryWidget.last;
  String? _error;
  Timer? _timer;

  late final ImmichService _immich = context.read<ImmichService>();

  /// Whether the panel has an Immich to ask. The dashboard needs none, so a
  /// panel may well have none yet: then nothing is asked until one is
  /// connected.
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
    _timer ??= everyWhileShown(const Duration(minutes: 15), () => _load());
  }

  void _connectionChanged() {
    if (!mounted || _connected == _wasConnected) return;
    _wasConnected = _connected;
    if (_connected) {
      _start();
      return;
    }
    _timer?.cancel();
    _timer = null;
    // Another server's figures, should one be connected next.
    ImmichLibraryWidget.last = null;
    setState(() {
      _stats = null;
      _error = null;
    });
  }

  @override
  void dispose() {
    _immich.config.removeListener(_connectionChanged);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (!ImmichLibraryWidget.fetch || !_connected) return;
    try {
      final s = await _immich.libraryStats();
      ImmichLibraryWidget.last = s;
      if (mounted) {
        setState(() {
          _stats = s;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = tr(
            'widget.immich_library.couldNotReachImmich',
            'Could not reach Immich',
          ),
        );
      }
    }
  }

  static String _count(int n) {
    final s = n.toString();
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
      out.write(s[i]);
    }
    return out.toString();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.w.theme;
    if (!_connected) {
      return _NotConnected(
        theme: t,
        icon: Icons.photo_library_outlined,
        label: tr('widget.immich_library.immichLibrary', 'Immich library'),
      );
    }
    final s = _stats;
    if (s == null) {
      return TileMessage(
        _error ?? tr('widget.immich_library.askingImmich', 'Asking Immich…'),
        theme: t,
      );
    }
    final media = context.read<ImmichService>();
    final showStrip =
        widget.w.option('showLatest', true) && s.latest.isNotEmpty;

    Widget figure(String value, String label) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          maxLines: 1,
          style: TextStyle(
            color: t.textPrimary,
            fontSize: 24,
            fontWeight: FontWeight.w700,
            height: 1.1,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        Text(label, style: TextStyle(color: t.textSecondary, fontSize: 10)),
      ],
    );

    return LayoutBuilder(
      builder: (context, c) {
        final strip = showStrip && c.maxHeight > 200;
        final numbers = FitCanvas(
          designHeight: 84,
          maxScale: 3,
          builder: (context, size) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TileLabel(
                icon: Icons.photo_library_outlined,
                text: tr(
                  'widget.immich_library.immichLibrary',
                  'Immich library',
                ),
                theme: t,
                size: 11,
              ),
              const Spacer(),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    figure(_count(s.photos), 'photos'),
                    const SizedBox(width: 18),
                    figure(_count(s.videos), 'videos'),
                    if (s.bytes != null) ...[
                      const SizedBox(width: 18),
                      figure(
                        shortSize(s.bytes!),
                        tr('widget.immich_library.inAll', 'in all'),
                      ),
                    ],
                  ],
                ),
              ),
              const Spacer(),
              Text(
                s.addedRecently == 0
                    ? tr(
                        'widget.immich_library.nothingNewInTheLast',
                        'Nothing new in the last {recentDays} days',
                        {'recentDays': s.recentDays},
                      )
                    : '${s.addedCapped ? 'Over ' : ''}${_count(s.addedRecently)} '
                          'added in the last ${s.recentDays} days',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: t.accent, fontSize: 11),
              ),
            ],
          ),
        );
        if (!strip) return numbers;
        final count = (c.maxWidth / (c.maxHeight * 0.34)).floor().clamp(
          2,
          s.latest.length,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 5, child: numbers),
            SizedBox(height: c.maxHeight * 0.04),
            Expanded(
              flex: 4,
              child: Row(
                children: [
                  for (var i = 0; i < count; i++) ...[
                    if (i > 0) SizedBox(width: c.maxWidth * 0.02),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          context.look.isLcars ? 0 : 10,
                        ),
                        child: RemoteImage(
                          url: media.thumbUrl(s.latest[i].id),
                          fallbackUrl: media.previewUrl(s.latest[i].id),
                          headers: media.authHeaders,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// What the tile shows on a panel with no Immich, asking nothing of it
/// meanwhile. The words are the albums tile's, so every language has them;
/// a tile with room for it offers the way to connect one too.
class _NotConnected extends StatelessWidget {
  const _NotConnected({
    required this.theme,
    required this.icon,
    required this.label,
  });

  final DashboardTheme theme;

  /// The tile's own heading, so it is plain which tile is saying so.
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = theme;
    final tileFont = DefaultTextStyle.of(context).style;
    return LayoutBuilder(
      builder: (context, c) {
        final labelH = (c.maxHeight * 0.1).clamp(18.0, 34.0);
        final room = c.maxHeight - labelH * 1.4;
        // The help and a button want about a two-by-two tile; a smaller one
        // has the words alone.
        final roomy = c.maxWidth >= 240 && room >= 190;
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
        final message = Center(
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
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: labelH,
              child: TileLabel(
                icon: icon,
                text: label,
                theme: t,
                size: labelH * 0.6,
              ),
            ),
            SizedBox(height: labelH * 0.4),
            Expanded(child: message),
          ],
        );
      },
    );
  }
}

final immichLibraryWidgetType = DashboardWidgetType(
  type: 'immich_library',
  category: WidgetCategory.photosAndMedia,
  name: 'Immich library',
  description:
      'Your Immich library in numbers — photos, videos, how much '
      'space it takes, how many added lately — with the newest photos along '
      'the bottom.',
  glyph: '🗂️',
  defaultWidth: 4,
  defaultHeight: 3,
  minWidth: 2,
  minHeight: 1,
  fitsItself: true,
  options: const [
    WidgetOption(
      key: 'showLatest',
      label: 'Show the newest photos',
      kind: OptionKind.boolean,
      defaultValue: true,
    ),
  ],
  preview: const [
    PreviewLine('5,429 photos · 301 videos', scale: 0.15),
    PreviewLine('22 GB in all', scale: 0.1, muted: true),
  ],
  build: (context, w) => ImmichLibraryWidget(w: w),
);

/// What this add-on brings: the panel registers each of these.
final widgetTypes = <DashboardWidgetType>[immichLibraryWidgetType];
