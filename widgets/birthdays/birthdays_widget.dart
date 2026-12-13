import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:home_canvas/services/bin_schedule.dart' show dateOnly, daysBetween;
import 'package:home_canvas/screens/setup_screen.dart';
import 'package:home_canvas/services/immich_service.dart';
import 'package:home_canvas/widgets/remote_image.dart';
import 'package:home_canvas/widgets/pause_when_hidden.dart';
import 'package:home_canvas/widgets/shown_timers.dart';
import 'package:home_canvas/dashboard/dashboard_theme.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/dashboard/widgets/fit_canvas.dart';
import 'package:home_canvas/dashboard/widgets/tile_bits.dart';
import 'package:home_canvas/l10n/dates.dart';
import 'package:home_canvas/l10n/l10n.dart';

/// Someone's next birthday.
@immutable
class NextBirthday {
  const NextBirthday(this.person, this.day, this.turning);

  final Person person;
  final DateTime day;

  /// The age they will be.
  final int turning;

  /// The next birthday on or after [today] for everyone with a birth date,
  /// soonest first. A 29 February birthday falls on the 28th in other years.
  static List<NextBirthday> upcoming(List<Person> people, DateTime today) {
    final d = dateOnly(today);
    final out = <NextBirthday>[];
    for (final p in people) {
      final b = p.birthDate;
      if (b == null) continue;
      DateTime on(int year) {
        final x = DateTime(year, b.month, b.day);
        return x.month == b.month ? x : DateTime(year, b.month + 1, 0);
      }

      var next = on(d.year);
      if (next.isBefore(d)) next = on(d.year + 1);
      out.add(NextBirthday(p, next, next.year - b.year));
    }
    out.sort((a, b) => a.day.compareTo(b.day));
    return out;
  }
}

/// "Today 🎂", "Tomorrow", "Sat", "14 Oct" — how far off a birthday is.
String birthdayWhen(int days, DateTime d) => switch (days) {
  0 => tr('widget.birthdays.today', 'Today 🎂'),
  1 => tr('widget.birthdays.tomorrow', 'Tomorrow'),
  < 7 => weekdayShort(d),
  _ => dayMonth(d),
};

/// Birthdays coming up, from the people Immich recognises in your photos —
/// with their faces.
class BirthdaysWidget extends StatefulWidget {
  const BirthdaysWidget({super.key, required this.w});

  final DashboardWidgetContext w;

  /// People to use instead of asking Immich, for tests.
  @visibleForTesting
  static List<Person>? debugPeople;

  @override
  State<BirthdaysWidget> createState() => _BirthdaysWidgetState();
}

class _BirthdaysWidgetState extends State<BirthdaysWidget>
    with PauseWhenHidden, ShownTimers {
  /// Shared by every tile; people and their birthdays change rarely.
  static (List<Person>, DateTime)? _cache;
  List<Person>? _people = _cache?.$1;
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
    _timer ??= everyWhileShown(const Duration(hours: 1), () => _load());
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
    // Another server's people, should one be connected next.
    _cache = null;
    setState(() {
      _people = null;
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
    if (!_connected) return;
    if (BirthdaysWidget.debugPeople != null) {
      setState(() => _people = BirthdaysWidget.debugPeople);
      return;
    }
    final c = _cache;
    if (c != null &&
        DateTime.now().difference(c.$2) < const Duration(hours: 6)) {
      setState(() => _people = c.$1);
      return;
    }
    try {
      final people = await _immich.people();
      _cache = (people, DateTime.now());
      if (mounted) setState(() => _people = people);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = tr(
            'widget.birthdays.couldNotReachImmich',
            'Could not reach Immich',
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.w.theme;
    if (!_connected) {
      return _NotConnected(
        theme: t,
        icon: Icons.cake_outlined,
        label: tr('widget.birthdays.birthdays', 'Birthdays'),
      );
    }
    final people = _people;
    if (people == null) {
      return TileMessage(
        _error ?? tr('widget.birthdays.askingImmich', 'Asking Immich…'),
        theme: t,
      );
    }
    final now = DateTime.now();
    final max = (int.tryParse('${widget.w.config.options['show'] ?? 4}') ?? 4)
        .clamp(1, 12);
    final list = NextBirthday.upcoming(people, now).take(max).toList();
    if (list.isEmpty) {
      return TileMessage(
        tr(
          'widget.birthdays.noBirthdaysYetInImmich',
          'No birthdays yet. In Immich, open a person and set their date of birth — they appear here.',
        ),
        theme: t,
      );
    }
    final media = context.read<ImmichService>();

    return LayoutBuilder(
      builder: (context, c) {
        final labelH = (c.maxHeight * 0.1).clamp(18.0, 34.0);
        final listH = c.maxHeight - labelH * 1.4;
        final rowH = math.min(listH / list.length, 96.0);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: labelH,
              child: TileLabel(
                icon: Icons.cake_outlined,
                text: tr('widget.birthdays.birthdays', 'Birthdays'),
                theme: t,
                size: labelH * 0.6,
              ),
            ),
            SizedBox(height: labelH * 0.4),
            for (final b in list)
              SizedBox(
                height: rowH,
                child: FitCanvas(
                  designHeight: 44,
                  maxScale: 3,
                  builder: (context, size) {
                    final days = daysBetween(now, b.day);
                    return Row(
                      children: [
                        ClipOval(
                          child: SizedBox.square(
                            dimension: 34,
                            child: BirthdaysWidget.debugPeople != null
                                ? ColoredBox(
                                    color: t.accent.withValues(alpha: 0.3),
                                  )
                                : RemoteImage(
                                    url: media.personThumbUrl(b.person.id),
                                    headers: media.authHeaders,
                                  ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                b.person.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: t.textPrimary,
                                  fontSize: 15,
                                  fontWeight: days == 0
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              Text(
                                'turns ${b.turning}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: t.textSecondary,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: Text(
                              birthdayWhen(days, b.day),
                              style: TextStyle(
                                color: days <= 1 ? t.accent : t.textSecondary,
                                fontSize: 13,
                                fontWeight: days <= 1
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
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

final birthdaysWidgetType = DashboardWidgetType(
  type: 'birthdays',
  category: WidgetCategory.photosAndMedia,
  name: 'Birthdays',
  description:
      'Birthdays coming up, with faces, from the people Immich '
      'recognises in your photos. Set a date of birth on a person in Immich '
      'and they appear here.',
  glyph: '🎂',
  defaultWidth: 3,
  defaultHeight: 3,
  minWidth: 2,
  minHeight: 1,
  fitsItself: true,
  options: const [
    WidgetOption(
      key: 'show',
      label: 'How many to show',
      kind: OptionKind.number,
      defaultValue: 4,
    ),
  ],
  preview: const [
    PreviewLine('🎂 Sam — Tomorrow · turns 9', scale: 0.13),
    PreviewLine('Jo — 14 Oct · turns 41', scale: 0.12, muted: true),
  ],
  build: (context, w) => BirthdaysWidget(w: w),
);

/// What this add-on brings: the panel registers each of these.
final widgetTypes = <DashboardWidgetType>[birthdaysWidgetType];
