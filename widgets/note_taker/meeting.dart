import 'dart:math';

import 'package:home_canvas/l10n/dates.dart';
import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/services/meeting_recorder.dart';
import 'package:home_canvas/time_format.dart';

/// What the AI made of a meeting.
class MeetingNotes {
  const MeetingNotes({
    required this.title,
    required this.summary,
    this.keyPoints = const [],
    this.decisions = const [],
    this.actions = const [],
    this.questions = const [],
  });

  /// Short and particular: "Boiler service and the hall radiator".
  final String title;

  /// Two to four sentences: what it was about and where it ended up.
  final String summary;

  /// What was talked about, the most important first.
  final List<String> keyPoints;

  /// What was agreed.
  final List<String> decisions;

  /// Who is to do what, and by when.
  final List<MeetingAction> actions;

  /// What was left open, or is to be found out.
  final List<String> questions;

  Map<String, Object?> toJson() => {
    'title': title,
    'summary': summary,
    'key_points': keyPoints,
    'decisions': decisions,
    'actions': [for (final a in actions) a.toJson()],
    'questions': questions,
  };

  /// From the AI's answer, or a saved meeting. Null when it has no summary
  /// to speak of: the rest is nothing without one.
  static MeetingNotes? fromJson(Object? j) {
    if (j is! Map) return null;
    final summary = _text(j['summary']);
    if (summary.isEmpty) return null;
    final title = _text(j['title']);
    return MeetingNotes(
      title: title.isEmpty ? tr('noteTaker.untitled', 'Meeting') : title,
      summary: summary,
      keyPoints: _texts(j['key_points']),
      decisions: _texts(j['decisions']),
      actions: [
        for (final a in j['actions'] is List ? j['actions'] as List : const [])
          ?MeetingAction.fromJson(a),
      ],
      questions: _texts(j['questions']),
    );
  }

  static String _text(Object? o) => o is String ? o.trim() : '';

  static List<String> _texts(Object? o) => [
    if (o is List)
      for (final s in o)
        if (_text(s).isNotEmpty) _text(s),
  ];
}

/// Something someone is to do: [who] (a name, or "Speaker 2", or empty when
/// it wasn't said), [what], and [when] if a time was given.
class MeetingAction {
  const MeetingAction({this.who = '', required this.what, this.when = ''});

  final String who;
  final String what;
  final String when;

  Map<String, Object?> toJson() => {'who': who, 'what': what, 'when': when};

  static MeetingAction? fromJson(Object? j) {
    if (j is String && j.trim().isNotEmpty) {
      return MeetingAction(what: j.trim());
    }
    if (j is! Map) return null;
    final what = MeetingNotes._text(j['what']);
    if (what.isEmpty) return null;
    return MeetingAction(
      who: MeetingNotes._text(j['who']),
      what: what,
      when: MeetingNotes._text(j['when']),
    );
  }
}

/// Where a meeting has got to on its way to notes.
enum MeetingStage {
  /// Being recorded now.
  recording,

  /// Recorded; the notes are being written.
  writing,

  /// The AI could not be reached, or failed: it will be asked again.
  waiting,

  /// Notes written.
  done,
}

/// One meeting: what was said, by whom, and the notes made of it.
class Meeting {
  Meeting({
    required this.id,
    required this.started,
    this.length = Duration.zero,
    List<HeardLine>? lines,
    Map<int, String>? names,
    this.speakers = 0,
    this.notes,
    this.stage = MeetingStage.recording,
    this.problem,
    this.complete = true,
    this.exported,
  }) : lines = lines ?? [],
       names = names ?? {};

  /// A new one, starting [now].
  factory Meeting.begin(DateTime now) => Meeting(id: newId(now), started: now);

  /// Sortable by time, and not guessable from it: the meeting's page on the
  /// home network is found by it.
  static String newId(DateTime now) {
    String two(int n) => n.toString().padLeft(2, '0');
    final r = Random.secure();
    final tail = List.generate(
      8,
      (_) => r.nextInt(36).toRadixString(36),
    ).join();
    return '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}-$tail';
  }

  static final idPattern = RegExp(r'^\d{8}-\d{4}-[a-z0-9]{8}$');

  final String id;
  final DateTime started;
  Duration length;
  List<HeardLine> lines;

  /// What each voice is called, once someone has said: 0 → "Sam".
  final Map<int, String> names;

  /// How many voices were told apart; 0 when they weren't.
  int speakers;

  MeetingNotes? notes;
  MeetingStage stage;

  /// Why the notes aren't written yet, while [stage] is
  /// [MeetingStage.waiting].
  String? problem;

  /// False when the recorder stopped by itself partway.
  bool complete;

  /// The Markdown file it was last written to, to replace when it is
  /// written again under another title.
  String? exported;

  /// What to call it: the notes' title, or when it was.
  String get title => notes?.title ?? tr('noteTaker.untitled', 'Meeting');

  /// What [speaker] is called: its name, or "Speaker 1".
  String speakerName(int? speaker) {
    if (speaker == null) return '';
    final named = names[speaker]?.trim() ?? '';
    return named.isNotEmpty
        ? named
        : tr('noteTaker.speaker', 'Speaker {n}', {'n': '${speaker + 1}'});
  }

  /// What was said, a turn at a time — the lines one voice said running
  /// together — for the AI and for reading: "[04:12] Sam: …".
  String transcript({List<HeardLine>? only}) {
    final out = StringBuffer();
    int? last;
    var first = true;
    for (final line in only ?? lines) {
      final who = line.speaker;
      if (first || who != last || who == null) {
        if (!first) out.write('\n');
        out.write('[${clock(line.start)}] ');
        if (who != null) out.write('${speakerName(who)}: ');
        out.write(line.text);
      } else {
        out.write(' ${line.text}');
      }
      last = who;
      first = false;
    }
    return out.toString();
  }

  /// Seconds as "04:12", or "1:04:12" past an hour.
  static String clock(double seconds) {
    final s = seconds.round();
    String two(int n) => n.toString().padLeft(2, '0');
    final h = s ~/ 3600, m = s % 3600 ~/ 60, rest = s % 60;
    return h > 0 ? '$h:${two(m)}:${two(rest)}' : '${two(m)}:${two(rest)}';
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'started': started.toIso8601String(),
    'seconds': length.inMilliseconds / 1000,
    'speakers': speakers,
    'names': {for (final e in names.entries) '${e.key}': e.value},
    'stage': stage.name,
    'problem': ?problem,
    'complete': complete,
    'exported': ?exported,
    'notes': ?notes?.toJson(),
    'lines': [for (final l in lines) l.toJson()],
  };

  static Meeting? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], started = DateTime.tryParse('${j['started']}');
    if (id is! String || !idPattern.hasMatch(id) || started == null) {
      return null;
    }
    final seconds = j['seconds'];
    final names = j['names'];
    final speakers = j['speakers'];
    return Meeting(
      id: id,
      started: started,
      length: seconds is num
          ? Duration(milliseconds: (seconds * 1000).round())
          : Duration.zero,
      lines: [
        for (final l in j['lines'] is List ? j['lines'] as List : const [])
          ?HeardLine.fromJson(l),
      ],
      names: {
        if (names is Map)
          for (final e in names.entries)
            if (int.tryParse('${e.key}') != null && e.value is String)
              int.parse('${e.key}'): e.value as String,
      },
      speakers: speakers is int ? speakers : 0,
      notes: MeetingNotes.fromJson(j['notes']),
      stage: MeetingStage.values.asNameMap()[j['stage']] ?? MeetingStage.done,
      problem: j['problem'] is String ? j['problem'] as String : null,
      complete: j['complete'] != false,
      exported: j['exported'] is String ? j['exported'] as String : null,
    );
  }

  /// The meeting as a Markdown file: the notes, then everything said.
  String markdown() {
    final out = StringBuffer('# ${_oneLine(title)}\n\n');
    out.write('${longDate(started)} · ${minutes(length)}');
    final voices = [
      for (var s = 0; s < speakers; s++) speakerName(s),
    ];
    if (voices.isNotEmpty) out.write(' · ${voices.join(', ')}');
    out.write('\n\n');
    final n = notes;
    if (n != null) {
      out.write('## ${tr('noteTaker.summary', 'Summary')}\n\n${n.summary}\n\n');
      void list(String heading, List<String> items) {
        if (items.isEmpty) return;
        out.write('## $heading\n\n');
        for (final i in items) {
          out.write('- ${_oneLine(i)}\n');
        }
        out.write('\n');
      }

      list(tr('noteTaker.keyPoints', 'Key points'), n.keyPoints);
      list(tr('noteTaker.decisions', 'Decisions'), n.decisions);
      if (n.actions.isNotEmpty) {
        out.write('## ${tr('noteTaker.actions', 'Actions')}\n\n');
        for (final a in n.actions) {
          out.write('- [ ] ${actionLine(a)}\n');
        }
        out.write('\n');
      }
      list(tr('noteTaker.questions', 'Open questions'), n.questions);
    }
    out.write('## ${tr('noteTaker.transcript', 'Transcript')}\n\n');
    for (final turn in transcript().split('\n')) {
      if (turn.isNotEmpty) out.write('$turn\n\n');
    }
    return out.toString();
  }

  /// "Sam: ring the engineer (Monday)".
  static String actionLine(MeetingAction a) {
    final who = a.who.isEmpty ? '' : '**${_oneLine(a.who)}**: ';
    final when = a.when.isEmpty ? '' : ' (${_oneLine(a.when)})';
    return '$who${_oneLine(a.what)}$when';
  }

  static String _oneLine(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

  /// "Friday 5 December 2026, 10:32", in the panel's language.
  static String longDate(DateTime t) =>
      '${weekdayName(t)} ${fullDate(t)}, ${hhmm(t)}';

  /// The same in English, whatever the panel speaks, for the AI: the date
  /// it works out "next Monday" from.
  static String englishDate(DateTime t) {
    return '${englishDay(t)} ${t.year}, ${hhmm(t)}';
  }

  /// "Monday 7 December", in English, for the AI.
  static String englishDay(DateTime t) {
    const days = [
      'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday',
      'Sunday', //
    ];
    const months = [
      'January', 'February', 'March', 'April', 'May', 'June', 'July',
      'August', 'September', 'October', 'November', 'December', //
    ];
    return '${days[t.weekday - 1]} ${t.day} ${months[t.month - 1]}';
  }

  /// "24 min", "1 h 05 min".
  static String minutes(Duration d) {
    final m = (d.inSeconds / 60).round();
    if (m < 60) return tr('noteTaker.minutes', '{n} min', {'n': '$m'});
    return tr('noteTaker.hoursMinutes', '{h} h {m} min', {
      'h': '${m ~/ 60}',
      'm': (m % 60).toString().padLeft(2, '0'),
    });
  }
}
