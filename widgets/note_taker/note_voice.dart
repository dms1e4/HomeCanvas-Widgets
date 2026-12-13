import 'dart:async';

import 'package:home_canvas/l10n/l10n.dart';

import 'note_taker_service.dart';

/// What was asked of the note taker by voice.
enum NoteCommand { start, stop }

/// "Hey canvas, take notes" and "…stop taking notes". Voice control rests
/// while a meeting is recorded, so the stop is heard only where words come
/// from elsewhere: the panel's control API.
///
/// Only what says notes, a meeting or recording one: a plain "stop" is the
/// music's, and goes on to it.
class NoteVoice {
  NoteVoice(this.taker);

  final NoteTaker taker;

  static final _start = RegExp(
    r'^(please )?(start |begin )?(taking |take |making |make )(some |the )?'
    r'(meeting )?(notes|minutes)( please)?$|'
    r'^(please )?(start|begin) (the )?(note taker|notetaker|meeting notes)'
    r'( please)?$|'
    r'^(please )?(start )?record(ing)? (the |this )?meeting( please)?$',
  );

  static final _stop = RegExp(
    r'^(please )?(stop|end|finish) (taking |making |the )?'
    r'(meeting )?(notes|minutes|note taker|notetaker)( please)?$|'
    r'^(please )?(stop|end|finish) (recording )?(the |this )?meeting'
    r'( please)?$|'
    r'^(please )?(stop|end|finish) recording( the| this)?( meeting)?'
    r'( please)?$',
  );

  /// What [heard] asks of the note taker, if anything.
  static NoteCommand? command(String heard) {
    final said = heard
        .toLowerCase()
        .replaceAll(RegExp(r"[^a-z' ]"), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (_start.hasMatch(said)) return NoteCommand.start;
    if (_stop.hasMatch(said)) return NoteCommand.stop;
    return null;
  }

  /// For `AddonHost.hear`: does it, and says what was done; null when it
  /// wasn't for the note taker.
  String? hear(String heard) {
    switch (command(heard)) {
      case NoteCommand.start:
        if (taker.recorder.busy) {
          return tr('noteTaker.already', 'Already taking notes');
        }
        taker.recorder.dismiss();
        unawaited(taker.start());
        return tr('noteTaker.recording', 'Taking notes');
      case NoteCommand.stop:
        if (taker.current == null) {
          return tr('noteTaker.notTaking', 'Not taking notes');
        }
        unawaited(taker.stop());
        return tr('noteTaker.stopped', 'Notes stopped');
      case null:
        return null;
    }
  }
}
