import 'dart:async';

import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/services/bluesky_api.dart' show BlueskyAccount;

import 'cheerlights_colours.dart';
import 'cheerlights_feed.dart';
import 'cheerlights_send.dart';

/// CheerLights named, as the panel's recognisers write it down: "cheer
/// lights", "cheerlight", and the "cheerleaders" they sometimes hear.
final _mention = RegExp(
  r'\bcheer\s*(lights?|leaders?)\b',
  caseSensitive: false,
);

/// "Hey canvas, make CheerLights purple": a colour said is sent, as the
/// tile sends one, from the Bluesky account a CheerLights tile is given.
/// "What colour is CheerLights?" says what it is, while a tile is watching.
class CheerVoice {
  CheerVoice({
    required this.account,
    CheerSender? sender,
    CheerFeed? feed,
    DateTime Function()? clock,
  }) : sender = sender ?? CheerSender.shared,
       feed = feed ?? CheerFeed.shared,
       _clock = clock ?? DateTime.now;

  /// The account to post from: the first CheerLights tile's that has one.
  final BlueskyAccount? Function() account;
  final CheerSender sender;
  final CheerFeed feed;
  final DateTime Function() _clock;

  DateTime? _lastAt;
  String? _lastSaid;

  /// Each thing said may be asked about twice, once as each recogniser made
  /// it out: within this, the answer already given stands, and nothing is
  /// sent again.
  static const _same = Duration(seconds: 8);

  /// What to show for [heard], or null when it is not about CheerLights.
  String? hear(String heard) {
    if (!_mention.hasMatch(heard)) return null;
    final now = _clock();
    final last = _lastAt;
    if (last != null && now.difference(last) < _same) return _lastSaid;
    final said = _answer(heard);
    _lastAt = now;
    _lastSaid = said;
    return said;
  }

  String _answer(String heard) {
    final colours = cheerColoursIn(heard);
    if (colours.isEmpty) {
      final now = feed.colour;
      if (now != null && feed.live) {
        return tr('widget.cheerlights.voice.now', 'CheerLights is {colour}.', {
          'colour': now.label.toLowerCase(),
        });
      }
      return tr(
        'widget.cheerlights.voice.sayAColour',
        'Say a colour for CheerLights: red, green, blue, cyan, white, old lace, purple, magenta, yellow, orange or pink.',
      );
    }
    final from = account();
    if (from == null) {
      return tr(
        'widget.cheerlights.voice.noAccount',
        'To send a colour, give a CheerLights tile a Bluesky handle and an app password in the editor.',
      );
    }
    final left = sender.wait(from);
    if (left != null) {
      return tr(
        'widget.cheerlights.wait',
        'CheerLights takes one colour every 30 seconds. Try again in {seconds} s.',
        {'seconds': '${(left.inMilliseconds / 1000).ceil()}'},
      );
    }
    unawaited(sender.send(from, colours));
    return tr(
      'widget.cheerlights.voice.sending',
      'Asking CheerLights for {colours}.',
      {'colours': colours.map((c) => c.label.toLowerCase()).join(', ')},
    );
  }
}
