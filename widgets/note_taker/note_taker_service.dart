import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/services/computer_power.dart';
import 'package:home_canvas/services/device_channel.dart';
import 'package:home_canvas/services/meeting_recorder.dart';

import 'meeting.dart';
import 'note_store.dart';
import 'note_writer.dart';

/// The note taker: records a meeting, then has the AI write it up.
///
/// The words are heard on the panel as they are said ([MeetingRecorder]).
/// When the recording stops, what was said goes to the AI server on the
/// home network for notes — waking the computer it runs on first, if it is
/// asleep and PC control can wake it. A meeting whose notes could not be
/// written yet waits, and is tried again.
class NoteTaker extends ChangeNotifier {
  NoteTaker({
    required this.recorder,
    required this.store,
    required this.settings,
    this.power,
    this.channel,
    this.pagesAddress,
    NoteWriter Function(AiServer)? writer,
    DateTime Function()? clock,
    this.serverWait = const Duration(minutes: 4),
    this.serverPoll = const Duration(seconds: 10),
  }) : _writer = writer ?? NoteWriter.new,
       _clock = clock ?? DateTime.now {
    recorder.addListener(_onRecorder);
    recorder.startOrStop = startOrStop;
  }

  final MeetingRecorder recorder;
  final NoteStore store;
  NoteSettings settings;

  /// PC control's computers, for waking the AI's; null without the add-on.
  final ComputerPower? Function()? power;

  /// What notes are sent to phones and computers through; null without it.
  final DeviceChannel? channel;

  /// Where the meetings' pages are on the home network, or null while the
  /// panel has no web address.
  final String? Function()? pagesAddress;

  final NoteWriter Function(AiServer) _writer;
  final DateTime Function() _clock;

  /// How long a woken computer has to bring the AI server up.
  final Duration serverWait;
  final Duration serverPoll;

  /// Every meeting kept, the newest first.
  List<Meeting> get meetings => List.unmodifiable(_meetings);
  final _meetings = <Meeting>[];

  /// The meeting being recorded, or finished and being stopped.
  Meeting? get current => _current;
  Meeting? _current;

  /// What is being done for a meeting now, by its id: "Waking study…".
  String? doing(Meeting m) => _doing[m.id];
  final _doing = <String, String>{};

  /// Something to show once, on the tile: "Nothing was heard".
  String? get notice => _notice;
  String? _notice;

  bool _loaded = false;
  Timer? _tick;
  Timer? _retry;
  bool _dirty = false;
  DateTime _savedAt = DateTime.fromMillisecondsSinceEpoch(0);
  final _tries = <String, int>{};

  /// How many times a waiting meeting is tried by itself before it is left
  /// for someone to press "Write the notes".
  static const triesAlone = 6;
  static const retryEvery = Duration(minutes: 15);

  /// Reads the meetings, and carries on with any left unfinished when the
  /// panel last stopped.
  Future<void> load() async {
    final found = await store.load();
    _meetings
      ..clear()
      ..addAll(found);
    _loaded = true;
    for (final m in _meetings) {
      if (m.stage == MeetingStage.recording || m.stage == MeetingStage.writing) {
        // The panel stopped partway through: what was heard is all there is.
        if (m.stage == MeetingStage.recording) m.complete = false;
        if (m.lines.isEmpty) {
          unawaited(store.delete(m));
          continue;
        }
        m.stage = MeetingStage.waiting;
        unawaited(store.save(m));
      }
    }
    _meetings.removeWhere((m) => m.lines.isEmpty && m.notes == null);
    notifyListeners();
    _retry = Timer.periodic(retryEvery, (_) => _retryWaiting());
    unawaited(_retryWaiting());
  }

  Future<void> saveSettings(NoteSettings to) async {
    settings = to;
    notifyListeners();
    await store.saveSettings(to);
  }

  /// Starts recording a meeting. False when one is already, or the
  /// recorder could not start (it says why).
  Future<bool> start() async {
    if (recorder.busy) return false;
    _notice = null;
    final meeting = Meeting.begin(_clock());
    final started = await recorder.start(
      microphone: settings.microphone.isEmpty ? null : settings.microphone,
    );
    if (!started) return false;
    _current = meeting;
    _meetings.insert(0, meeting);
    _tick = Timer.periodic(const Duration(seconds: 15), (_) => checkTime());
    notifyListeners();
    return true;
  }

  /// Starts a meeting, or stops the one being recorded: for a key
  /// elsewhere, a StreamerDeck key.
  Future<void> startOrStop() async {
    if (_current != null) {
      await stop();
    } else {
      await start();
    }
  }

  /// Stops recording, and has the notes written.
  Future<void> stop() async {
    final meeting = _current;
    if (meeting == null) return;
    final heard = await recorder.stop();
    _ended(meeting, heard);
  }

  /// Stops recording and keeps nothing of it.
  Future<void> discard() async {
    final meeting = _current;
    _current = null;
    _tick?.cancel();
    await recorder.cancel();
    if (meeting != null) {
      _meetings.remove(meeting);
      await store.delete(meeting);
    }
    notifyListeners();
  }

  void _onRecorder() {
    final meeting = _current;
    if (meeting == null) return;
    if (recorder.lines.length != meeting.lines.length) {
      meeting.lines = List.of(recorder.lines);
      _dirty = true;
      // Saved as it goes, so a panel that restarts mid-meeting keeps what
      // was said; every half minute is plenty.
      if (_clock().difference(_savedAt) > const Duration(seconds: 30)) {
        _saveCurrent();
      }
    }
    // Stopped by itself: what it heard is kept, and written up.
    if (recorder.state == RecorderState.failed) {
      _ended(meeting, null, problem: recorder.problem);
      return;
    }
    notifyListeners();
  }

  void _saveCurrent() {
    final meeting = _current;
    if (meeting == null || !_dirty) return;
    _dirty = false;
    _savedAt = _clock();
    meeting.length = recorder.elapsed;
    unawaited(store.save(meeting));
  }

  /// Stops by itself after a quiet stretch, or a very long one: asked
  /// every quarter of a minute while recording.
  @visibleForTesting
  void checkTime() {
    final meeting = _current;
    if (meeting == null || recorder.state != RecorderState.recording) return;
    _saveCurrent();
    final elapsed = recorder.elapsed;
    final lastSaid = recorder.lines.isEmpty
        ? Duration.zero
        : Duration(milliseconds: (recorder.lines.last.end * 1000).round());
    final quiet = settings.quietMinutes;
    final longest = settings.longestMinutes;
    if ((quiet > 0 && elapsed - lastSaid > Duration(minutes: quiet)) ||
        (longest > 0 && elapsed > Duration(minutes: longest))) {
      unawaited(stop());
    }
  }

  void _ended(Meeting meeting, MeetingHeard? heard, {String? problem}) {
    if (_gone || !identical(_current, meeting)) return;
    _current = null;
    _tick?.cancel();
    if (heard != null) {
      meeting
        ..lines = heard.lines
        ..speakers = heard.speakers
        ..length = heard.length
        ..complete = heard.complete;
    } else {
      meeting
        ..lines = List.of(recorder.lines)
        ..complete = false;
      if (meeting.lines.isNotEmpty) {
        meeting.length = Duration(
          milliseconds: (meeting.lines.last.end * 1000).round(),
        );
      }
    }
    if (meeting.lines.isEmpty) {
      _meetings.remove(meeting);
      unawaited(store.delete(meeting));
      _notice =
          problem ?? tr('noteTaker.nothingHeard', 'Nothing was heard to note.');
      notifyListeners();
      return;
    }
    meeting.stage = MeetingStage.writing;
    unawaited(store.save(meeting));
    notifyListeners();
    unawaited(write(meeting));
  }

  /// Has the notes of [meeting] written — again, if they were already.
  Future<void> write(Meeting meeting) async {
    if (_doing.containsKey(meeting.id) || identical(meeting, _current)) return;
    final ai = settings.ai;
    if (!ai.isSet) {
      _wait(
        meeting,
        tr(
          'noteTaker.noServer',
          'Set the AI server in Settings to have notes written.',
        ),
      );
      return;
    }
    final writer = _writer(ai);
    _busy(meeting, tr('noteTaker.checking', 'Finding the AI…'));
    try {
      var found = await writer.check();
      if (found == AiCheck.unreachable && settings.wake.isNotEmpty) {
        found = await _wake(meeting, writer);
      }
      if (found != AiCheck.ready) {
        _wait(meeting, _why(found, ai));
        return;
      }
      _busy(meeting, tr('noteTaker.writing', 'Writing the notes…'));
      meeting.notes = await writer.write(meeting);
      meeting
        ..stage = MeetingStage.done
        ..problem = null;
      _tries.remove(meeting.id);
      await _deliver(meeting);
      await store.save(meeting);
    } on AiProblem catch (e) {
      _wait(meeting, e.message);
    } catch (e) {
      debugPrint('Note taker: writing ${meeting.id}: $e');
      _wait(meeting, tr('noteTaker.failed', 'The notes could not be written.'));
    } finally {
      _doing.remove(meeting.id);
      notifyListeners();
    }
  }

  /// Wakes the AI's computer, and waits for the server on it to answer.
  Future<AiCheck> _wake(Meeting meeting, NoteWriter writer) async {
    final pcs = power?.call();
    if (pcs == null) return AiCheck.unreachable;
    final name = settings.wake;
    _busy(meeting, tr('noteTaker.waking', 'Waking {name}…', {'name': name}));
    final woke = await pcs.setPower(true, named: name);
    if (woke != PcSwitch.done && woke != PcSwitch.already) {
      return AiCheck.unreachable;
    }
    _busy(meeting, tr('noteTaker.waitingForAi', 'Waiting for the AI…'));
    // Counted rather than timed: each check may itself take seconds.
    final tries = serverPoll.inMilliseconds <= 0
        ? 1
        : max(1, serverWait.inMilliseconds ~/ serverPoll.inMilliseconds);
    for (var i = 0; i < tries; i++) {
      final found = await writer.check();
      if (found != AiCheck.unreachable) return found;
      await Future<void>.delayed(serverPoll);
    }
    return AiCheck.unreachable;
  }

  String _why(AiCheck found, AiServer ai) => switch (found) {
    AiCheck.noModel => tr(
      'noteTaker.noModel',
      'The AI server has no model called {model}.',
      {'model': ai.model},
    ),
    AiCheck.refused => tr(
      'noteTaker.refused',
      'The AI server turned the key away.',
    ),
    _ =>
      settings.wake.isEmpty
          ? tr(
              'noteTaker.unreachable',
              'The AI server isn’t answering. The notes will be written '
                  'once it is.',
            )
          : tr(
              'noteTaker.unreachableWoken',
              '{name} didn’t wake, or its AI server isn’t answering. The '
                  'notes will be written once it is.',
              {'name': settings.wake},
            ),
  };

  /// The Markdown file, and the notes sent where they go.
  Future<void> _deliver(Meeting meeting) async {
    if (settings.folder.trim().isNotEmpty) {
      try {
        await NoteStore.export(meeting, settings.folder);
      } catch (e) {
        debugPrint('Note taker: Markdown to ${settings.folder}: $e');
      }
    }
    final url = pageOf(meeting);
    final to = channel;
    if (url == null || to == null || settings.sendTo.isEmpty) return;
    for (final d in to.devices) {
      if (!settings.sendTo.contains(d.label)) continue;
      try {
        await to.send(
          d,
          url: url,
          title: meeting.title,
          from: tr('noteTaker.name', 'Note taker'),
        );
      } catch (e) {
        debugPrint('Note taker: sending to ${d.label}: $e');
      }
    }
  }

  /// [meeting]'s page on the home network, or null while there is none.
  String? pageOf(Meeting meeting) {
    final at = pagesAddress?.call();
    return at == null ? null : '${at}m/${meeting.id}';
  }

  Future<void> _retryWaiting() async {
    if (!_loaded) return;
    for (final m in List.of(_meetings)) {
      if (m.stage != MeetingStage.waiting || _doing.containsKey(m.id)) {
        continue;
      }
      final tries = _tries[m.id] ?? 0;
      if (tries >= triesAlone) continue;
      _tries[m.id] = tries + 1;
      await write(m);
    }
  }

  void _busy(Meeting m, String what) {
    _doing[m.id] = what;
    notifyListeners();
  }

  void _wait(Meeting m, String why) {
    m
      ..stage = MeetingStage.waiting
      ..problem = why;
    unawaited(store.save(m));
    notifyListeners();
  }

  /// Calls voice [speaker] of [meeting] [name], in its notes as well.
  Future<void> rename(Meeting meeting, int speaker, String name) async {
    final before = meeting.speakerName(speaker);
    final clean = name.trim();
    if (clean.isEmpty) {
      meeting.names.remove(speaker);
    } else {
      meeting.names[speaker] = clean;
    }
    final after = meeting.speakerName(speaker);
    final notes = meeting.notes;
    if (notes != null && before != after) {
      String swap(String s) => s.replaceAll(before, after);
      meeting.notes = MeetingNotes(
        title: swap(notes.title),
        summary: swap(notes.summary),
        keyPoints: [for (final s in notes.keyPoints) swap(s)],
        decisions: [for (final s in notes.decisions) swap(s)],
        actions: [
          for (final a in notes.actions)
            MeetingAction(who: swap(a.who), what: swap(a.what), when: a.when),
        ],
        questions: [for (final s in notes.questions) swap(s)],
      );
    }
    notifyListeners();
    await store.save(meeting);
    if (meeting.stage == MeetingStage.done && settings.folder.isNotEmpty) {
      try {
        await NoteStore.export(meeting, settings.folder);
        await store.save(meeting);
      } catch (_) {}
    }
  }

  Future<void> delete(Meeting meeting) async {
    if (identical(meeting, _current)) return;
    _meetings.remove(meeting);
    notifyListeners();
    await store.delete(meeting);
  }

  /// The tile has shown [notice].
  void seen() {
    if (_notice == null) return;
    _notice = null;
    notifyListeners();
  }

  /// Disposed: a recording or a write still finishing touches nothing.
  bool _gone = false;

  @override
  void notifyListeners() {
    if (!_gone) super.notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    recorder.removeListener(_onRecorder);
    if (recorder.startOrStop == startOrStop) recorder.startOrStop = null;
    _tick?.cancel();
    _retry?.cancel();
    super.dispose();
  }
}
