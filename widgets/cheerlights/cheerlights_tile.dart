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
/// when, and the colours before it. Touched, it offers the eleven to send.
class CheerTile extends StatefulWidget {
  const CheerTile({super.key, required this.w, this.feed, this.sender});

  final DashboardWidgetContext w;

  /// Stand-ins for the tests; the shared ones otherwise.
  final CheerFeed? feed;
  final CheerSender? sender;

  @override
  State<CheerTile> createState() => _CheerTileState();
}

class _CheerTileState extends State<CheerTile> with PauseWhenHidden {
  late final CheerFeed _feed = widget.feed ?? CheerFeed.shared;
  bool _watching = false;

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
    builder: (_) => CheerPicker(
      account: cheerAccountOf(widget.w.config.options),
      feed: _feed,
      sender: widget.sender ?? CheerSender.shared,
    ),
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
    final since = _feed.since;
    // The colours before this one, newest first.
    final before = [
      for (final change in _feed.history.skip(since == null ? 0 : 1))
        change.colour,
    ];
    return Semantics(
      button: true,
      label: tr('widget.cheerlights.isNow', 'CheerLights is {colour}', {
        'colour': colour.label,
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _pick,
        child: FitCanvas(
          designHeight: 120,
          maxScale: 3,
          builder: (context, size) {
            final name = _Name(colour: colour, since: since, theme: t);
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
                      Expanded(child: name),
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
        ),
      ),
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

class _CheerPickerState extends State<CheerPicker> {
  CheerColour? _picked;
  CheerSent? _result;
  bool _sending = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_changed);
    _countDown();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Redrawn each second while CheerLights' half-minute runs, so the time
  /// left is true and the colours come back when it is up.
  void _countDown() {
    _tick?.cancel();
    final a = widget.account;
    if (a == null || widget.sender.wait(a) == null) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (widget.sender.wait(a) == null) _tick?.cancel();
    });
  }

  Future<void> _send(CheerColour colour) async {
    final a = widget.account;
    if (a == null) return;
    setState(() {
      _sending = true;
      _picked = colour;
      _result = null;
    });
    final result = await widget.sender.send(a, [colour]);
    if (!mounted) return;
    setState(() {
      _sending = false;
      _result = result;
    });
    _countDown();
  }

  @override
  void dispose() {
    _tick?.cancel();
    widget.feed.removeListener(_changed);
    super.dispose();
  }

  String? _status(Duration? wait) {
    final picked = _picked?.label.toLowerCase() ?? '';
    if (_sending) {
      return tr('widget.cheerlights.sending', 'Sending {colour}…', {
        'colour': picked,
      });
    }
    final waiting = wait == null
        ? null
        : tr(
            'widget.cheerlights.wait',
            'CheerLights takes one colour every 30 seconds. Try again in {seconds} s.',
            {'seconds': '${(wait.inMilliseconds / 1000).ceil()}'},
          );
    return switch (_result) {
      CheerSent.sent when wait != null => tr(
        'widget.cheerlights.sentWait',
        'Sent {colour}. The lights change when CheerLights reads the post, usually within seconds. Another colour in {seconds} s.',
        {'colour': picked, 'seconds': '${(wait.inMilliseconds / 1000).ceil()}'},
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
      CheerSent.tooSoon || null => waiting,
    };
  }

  @override
  Widget build(BuildContext context) {
    final look = context.look;
    final a = widget.account;
    final wait = a == null ? null : widget.sender.wait(a);
    final can = a != null && !_sending && wait == null;
    final now = widget.feed.colour;
    final status = _status(wait);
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
                    enabled: can,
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
                  status ?? '',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color:
                        _result == CheerSent.refused ||
                            _result == CheerSent.failed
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
  });

  final CheerColour colour;
  final bool current;
  final bool enabled;
  final VoidCallback onTap;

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
            width: 84,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colour.colour,
                    border: Border.all(
                      color: current
                          ? look.accent
                          : look.textSecondary.withValues(alpha: 0.35),
                      width: current ? 4 : 1,
                    ),
                  ),
                  child: current
                      ? Icon(Icons.check_rounded, color: colour.ink, size: 32)
                      : null,
                ),
                const SizedBox(height: 6),
                Text(
                  colour.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: look.textPrimary, fontSize: 14),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
