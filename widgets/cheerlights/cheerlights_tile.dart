import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/fit_canvas.dart';
import 'package:home_canvas/dashboard/widgets/tile_bits.dart';
import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/look.dart';
import 'package:home_canvas/services/bluesky_api.dart';
import 'package:home_canvas/time_format.dart';
import 'package:home_canvas/widgets/pause_when_hidden.dart';

import 'cheerlights_colours.dart';
import 'cheerlights_feed.dart';
import 'cheerlights_send.dart';

/// The Bluesky account a tile's settings give, or null without both a
/// handle and an app password: the tile then only shows the colour.
BlueskyAccount? cheerAccountOf(Map<String, dynamic> options) {
  final handle = blueskyIdentifier('${options['handle'] ?? ''}');
  final password = '${options['appPassword'] ?? ''}'.trim();
  if (handle.isEmpty || password.isEmpty) return null;
  return BlueskyAccount(identifier: handle, password: password);
}

/// The CheerLights colour, live: a light glowing in it, its name, since
/// when, and the colours before it.
///
/// To send one: on a tile big enough for the eleven colours at a size for a
/// finger, they are on it, and a touch sends one; on a smaller one, or one
/// with no account to send from, a touch opens them in [CheerPicker].
class CheerTile extends StatefulWidget {
  const CheerTile({super.key, required this.w, this.feed, this.sender});

  final DashboardWidgetContext w;

  /// Stand-ins for the tests; the shared ones otherwise.
  final CheerFeed? feed;
  final CheerSender? sender;

  /// Where the colours fit on a tile of [size] (inside its padding), each
  /// at least [least] across; null where they do not.
  static CheerGrid? gridFor(Size size) {
    const least = 52.0;
    if (size.width < 300) return null;
    final header = (size.height * 0.3).clamp(100.0, 150.0);
    final room =
        size.height - header - CheerGrid.gap - CheerGrid.statusHeight - 8;
    CheerGrid? best;
    for (final columns in const [11, 6, 4]) {
      final rows = (cheerPalette.length / columns).ceil();
      final cell = (size.width - (columns - 1) * CheerGrid.gap) / columns;
      final high =
          (room - (rows - 1) * CheerGrid.gap) / rows - CheerGrid.labelHeight;
      final disc = math.min(math.min(cell, high), 96.0);
      if (best == null || disc > best.disc) {
        best = CheerGrid(
          columns: columns,
          cell: cell,
          disc: disc,
          header: header,
        );
      }
    }
    return best != null && best.disc >= least ? best : null;
  }

  @override
  State<CheerTile> createState() => _CheerTileState();
}

/// How the colours sit on a tile big enough for them.
class CheerGrid {
  const CheerGrid({
    required this.columns,
    required this.cell,
    required this.disc,
    required this.header,
  });

  static const gap = 10.0;
  static const labelHeight = 22.0;
  static const statusHeight = 40.0;

  final int columns;

  /// The width each colour has, its name under it.
  final double cell;

  /// Across each colour's disc.
  final double disc;

  /// The height left at the top for the colour now.
  final double header;
}

class _CheerTileState extends State<CheerTile>
    with PauseWhenHidden, _Sends<CheerTile> {
  late final CheerFeed _feed = widget.feed ?? CheerFeed.shared;
  bool _watching = false;

  @override
  BlueskyAccount? get account => cheerAccountOf(widget.w.config.options);

  @override
  CheerSender get sender => widget.sender ?? CheerSender.shared;

  @override
  void initState() {
    super.initState();
    _feed.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _watch(shown);
  }

  // Connected only while it can be seen: not under a video, behind
  // Settings, or with the screen dark.
  @override
  void onShownChanged(bool shown) => _watch(shown);

  void _watch(bool shown) {
    if (shown == _watching) return;
    _watching = shown;
    if (shown) {
      _feed.attach();
    } else {
      _feed.detach();
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _feed.removeListener(_changed);
    if (_watching) _feed.detach();
    super.dispose();
  }

  Future<void> _pick() => showDialog<void>(
    context: context,
    builder: (_) => CheerPicker(account: account, feed: _feed, sender: sender),
  );

  @override
  Widget build(BuildContext context) {
    final t = widget.w.theme;
    final colour = _feed.colour;
    if (colour == null) {
      return TileMessage(
        _feed.unreachable
            ? tr(
                'widget.cheerlights.unreachable',
                'CheerLights cannot be reached just now.',
              )
            : tr('widget.cheerlights.listening', 'Listening for CheerLights…'),
        theme: t,
      );
    }
    final glance = Semantics(
      label: tr('widget.cheerlights.isNow', 'CheerLights is {colour}', {
        'colour': colour.label,
      }),
      child: _Glance(colour: colour, feed: _feed, theme: t),
    );
    final from = account;
    return LayoutBuilder(
      builder: (context, c) {
        final grid = from == null ? null : CheerTile.gridFor(c.biggest);
        if (grid == null) {
          return Semantics(
            button: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _pick,
              child: glance,
            ),
          );
        }
        final status =
            _status() ??
            tr(
              'widget.cheerlights.touchToSend',
              'Touch a colour to send it out, as a post on Bluesky from @{handle}.',
              {'handle': from!.identifier},
            );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: grid.header, child: glance),
            const SizedBox(height: CheerGrid.gap),
            Expanded(
              child: Center(
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: CheerGrid.gap,
                  runSpacing: CheerGrid.gap,
                  children: [
                    for (final x in cheerPalette)
                      _Swatch(
                        colour: x,
                        current: x == colour,
                        enabled: _canSend,
                        onTap: () => _send(x),
                        // A hair under the room, so rounding never pushes
                        // the last of a row onto the next.
                        width: grid.cell - 0.5,
                        size: grid.disc,
                        labelSize: 13,
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: CheerGrid.statusHeight,
              child: Semantics(
                liveRegion: true,
                child: Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _wentWrong
                        ? Theme.of(context).colorScheme.error
                        : t.textSecondary,
                    fontSize: 14,
                    height: 1.25,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The colour now, at a glance: the light, its name, since when, and the
/// colours before it, laid out for the shape it is given.
class _Glance extends StatelessWidget {
  const _Glance({
    required this.colour,
    required this.feed,
    required this.theme,
  });

  final CheerColour colour;
  final CheerFeed feed;
  final DashboardTheme theme;

  @override
  Widget build(BuildContext context) {
    final t = theme;
    final since = feed.since;
    // The colours before this one, newest first.
    final before = [
      for (final change in feed.history.skip(since == null ? 0 : 1))
        change.colour,
    ];
    return FitCanvas(
      designHeight: 120,
      maxScale: 3,
      builder: (context, size) {
        // One row: a strip, the light at one end and the colours before
        // trailing after its name.
        if (size.width >= 300) {
          return Row(
            children: [
              CheerOrb(colour: colour, size: 90, theme: t),
              const SizedBox(width: 22),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _Name(colour: colour, since: since, theme: t, size: 38),
                    if (before.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      _Before(colours: before, theme: t, size: 14),
                    ],
                  ],
                ),
              ),
            ],
          );
        }
        final label = TileLabel(
          icon: Icons.lightbulb_rounded,
          text: 'CheerLights',
          theme: t,
          size: 11,
        );
        // Narrow: the light above its name.
        if (size.width < 170) {
          return Column(
            children: [
              label,
              const SizedBox(height: 6),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, c) => CheerOrb(
                    colour: colour,
                    size: math.min(c.maxWidth, c.maxHeight) * 0.9,
                    theme: t,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              _Name(
                colour: colour,
                since: since,
                theme: t,
                centred: true,
                size: 20,
              ),
              if (before.isNotEmpty) ...[
                const SizedBox(height: 6),
                _Before(colours: before, theme: t, size: 10, centred: true),
              ],
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            label,
            const SizedBox(height: 8),
            Expanded(
              child: Row(
                children: [
                  CheerOrb(colour: colour, size: 52, theme: t),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _Name(colour: colour, since: since, theme: t),
                  ),
                ],
              ),
            ),
            if (before.isNotEmpty) ...[
              const SizedBox(height: 8),
              _Before(colours: before, theme: t),
            ],
          ],
        );
      },
    );
  }
}

/// The colour's name, made smaller rather than cut short where it is long
/// for its room, and since when.
class _Name extends StatelessWidget {
  const _Name({
    required this.colour,
    required this.since,
    required this.theme,
    this.centred = false,
    this.size = 26,
  });

  final CheerColour colour;
  final DateTime? since;
  final DashboardTheme theme;
  final bool centred;
  final double size;

  @override
  Widget build(BuildContext context) {
    final at = since;
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: centred
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            colour.label,
            maxLines: 1,
            style: TextStyle(
              color: theme.textPrimary,
              fontSize: size,
              height: 1.05,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (at != null)
          Text(
            tr('widget.cheerlights.since', 'Since {time}', {
              'time': hhmm(at.toLocal()),
            }),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: theme.textSecondary, fontSize: size * 0.45),
          ),
      ],
    );
  }
}

/// The colours before, newest first: as many as there is room for.
class _Before extends StatelessWidget {
  const _Before({
    required this.colours,
    required this.theme,
    this.size = 12,
    this.centred = false,
  });

  final List<CheerColour> colours;
  final DashboardTheme theme;
  final double size;
  final bool centred;

  @override
  Widget build(BuildContext context) {
    final gap = size * 0.45;
    return SizedBox(
      height: size,
      child: LayoutBuilder(
        builder: (context, c) {
          final room = ((c.maxWidth + gap) / (size + gap)).floor();
          return Row(
            mainAxisAlignment: centred
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: [
              for (final (i, colour) in colours.take(room).indexed) ...[
                if (i > 0) SizedBox(width: gap),
                _Dot(colour: colour, size: size, theme: theme),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// A light, glowing in [colour].
class CheerOrb extends StatelessWidget {
  const CheerOrb({
    super.key,
    required this.colour,
    required this.size,
    required this.theme,
  });

  final CheerColour colour;
  final double size;
  final DashboardTheme theme;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: const Duration(milliseconds: 600),
    curve: Curves.easeInOut,
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: colour.colour,
      // White and old lace on a light theme need an edge to be seen at all.
      border: Border.all(color: theme.textSecondary.withValues(alpha: 0.35)),
      boxShadow: [
        BoxShadow(
          color: colour.colour.withValues(alpha: 0.6),
          blurRadius: size * 0.5,
          spreadRadius: size * 0.05,
        ),
      ],
    ),
  );
}

class _Dot extends StatelessWidget {
  const _Dot({required this.colour, required this.size, required this.theme});

  final CheerColour colour;
  final double size;
  final DashboardTheme theme;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: colour.colour,
      border: Border.all(color: theme.textSecondary.withValues(alpha: 0.35)),
    ),
  );
}

/// Sending a colour, and what to say about it, the same on the tile and in
/// the picker: what was picked, how it went, and the half minute to wait.
mixin _Sends<T extends StatefulWidget> on State<T> {
  BlueskyAccount? get account;
  CheerSender get sender;

  CheerColour? _picked;
  CheerSent? _result;
  bool _sending = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    sender.addListener(_sendsChanged);
    _countDown();
  }

  @override
  void dispose() {
    _tick?.cancel();
    sender.removeListener(_sendsChanged);
    super.dispose();
  }

  // A colour set off or landed, from here or anywhere: by voice, say.
  void _sendsChanged() {
    if (!mounted) return;
    setState(() {});
    _countDown();
  }

  Duration? get _wait {
    final a = account;
    return a == null ? null : sender.wait(a);
  }

  bool get _canSend => account != null && !_sending && _wait == null;

  bool get _wentWrong =>
      _result == CheerSent.refused || _result == CheerSent.failed;

  /// Redrawn each second while CheerLights' half-minute runs, so the time
  /// left is true and the colours come back when it is up.
  void _countDown() {
    _tick?.cancel();
    _tick = null;
    if (_wait == null) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (_wait == null) {
        _tick?.cancel();
        _tick = null;
      }
    });
  }

  Future<void> _send(CheerColour colour) async {
    final a = account;
    if (a == null) return;
    setState(() {
      _sending = true;
      _picked = colour;
      _result = null;
    });
    final result = await sender.send(a, [colour]);
    if (!mounted) return;
    setState(() {
      _sending = false;
      _result = result;
    });
    _countDown();
  }

  /// What to say of the last colour sent, and of the wait; null for nothing.
  String? _status() {
    final picked = _picked?.label.toLowerCase() ?? '';
    if (_sending) {
      return tr('widget.cheerlights.sending', 'Sending {colour}…', {
        'colour': picked,
      });
    }
    final wait = _wait;
    final seconds = wait == null
        ? ''
        : '${(wait.inMilliseconds / 1000).ceil()}';
    return switch (_result) {
      CheerSent.sent when wait != null => tr(
        'widget.cheerlights.sentWait',
        'Sent {colour}. The lights change when CheerLights reads the post, usually within seconds. Another colour in {seconds} s.',
        {'colour': picked, 'seconds': seconds},
      ),
      CheerSent.sent => tr(
        'widget.cheerlights.sent',
        'Sent {colour}. The lights change when CheerLights reads the post, usually within seconds.',
        {'colour': picked},
      ),
      CheerSent.refused => tr(
        'widget.cheerlights.refused',
        'Bluesky turned the handle or app password away. Check them in the tile’s settings.',
      ),
      CheerSent.failed => tr(
        'widget.cheerlights.failed',
        'Bluesky could not be reached. Try again in a moment.',
      ),
      CheerSent.tooSoon || null =>
        wait == null
            ? null
            : tr(
                'widget.cheerlights.wait',
                'CheerLights takes one colour every 30 seconds. Try again in {seconds} s.',
                {'seconds': seconds},
              ),
    };
  }
}

/// The eleven colours, to send one. Says first that it goes as a post on
/// Bluesky, from whose account; without one, says how to give it one.
class CheerPicker extends StatefulWidget {
  const CheerPicker({
    super.key,
    required this.account,
    required this.feed,
    required this.sender,
  });

  final BlueskyAccount? account;
  final CheerFeed feed;
  final CheerSender sender;

  @override
  State<CheerPicker> createState() => _CheerPickerState();
}

class _CheerPickerState extends State<CheerPicker> with _Sends<CheerPicker> {
  @override
  BlueskyAccount? get account => widget.account;

  @override
  CheerSender get sender => widget.sender;

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.feed.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final look = context.look;
    final a = widget.account;
    final now = widget.feed.colour;
    return AlertDialog(
      // On a screen too short for it all, it scrolls rather than spilling.
      scrollable: true,
      title: Text(
        tr('widget.cheerlights.send.title', 'Send a colour to CheerLights'),
      ),
      content: SizedBox(
        width: 620,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              a == null
                  ? tr(
                      'widget.cheerlights.send.noAccount',
                      'CheerLights is set by a post on Bluesky. To send a colour from here, give this tile your Bluesky handle and an app password in the editor.',
                    )
                  : tr(
                      'widget.cheerlights.send.how',
                      'Lights all over the world change to the colour you pick. It goes as a post on Bluesky from @{handle}.',
                      {'handle': a.identifier},
                    ),
              style: TextStyle(color: look.textSecondary, fontSize: 16),
            ),
            const SizedBox(height: 22),
            Wrap(
              spacing: 18,
              runSpacing: 14,
              children: [
                for (final c in cheerPalette)
                  _Swatch(
                    colour: c,
                    current: c == now,
                    enabled: _canSend,
                    onTap: () => _send(c),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            // Room for three lines kept from the start, so the dialog does
            // not jump as what it says changes.
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 66),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _status() ?? '',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _wentWrong
                        ? Theme.of(context).colorScheme.error
                        : look.textPrimary,
                    fontSize: 16,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('widget.cheerlights.close', 'Close')),
        ),
      ],
    );
  }
}

/// One colour to send: a disc of it, sized for a finger, and its name.
class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.colour,
    required this.current,
    required this.enabled,
    required this.onTap,
    this.size = 68,
    this.width = 84,
    this.labelSize = 14,
  });

  final CheerColour colour;
  final bool current;
  final bool enabled;
  final VoidCallback onTap;
  final double size;
  final double width;
  final double labelSize;

  @override
  Widget build(BuildContext context) {
    final look = context.look;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: current,
      label: colour.label,
      child: Opacity(
        opacity: enabled ? 1 : 0.45,
        child: InkWell(
          onTap: enabled ? onTap : null,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: width,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colour.colour,
                    border: Border.all(
                      color: current
                          ? look.accent
                          : look.textSecondary.withValues(alpha: 0.35),
                      width: current ? math.max(3, size / 17) : 1,
                    ),
                  ),
                  child: current
                      ? Icon(
                          Icons.check_rounded,
                          color: colour.ink,
                          size: size * 0.47,
                        )
                      : null,
                ),
                SizedBox(height: labelSize * 0.4),
                Text(
                  colour.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: look.textPrimary,
                    fontSize: labelSize,
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
