import 'dart:convert';
import 'dart:io';

import 'package:home_canvas/l10n/l10n.dart';

import 'meeting.dart';
import 'note_store.dart';
import 'note_taker_service.dart';

/// The meetings as web pages on the panel's address, for a phone or a
/// computer at home: what "Send to…" sends, and somewhere to copy the
/// notes from. Reading only, like every add-on page.
///
///     /addon/note_taker/              every meeting
///     /addon/note_taker/m/<id>        one meeting's notes and transcript
///     /addon/note_taker/m/<id>.md     the same as a Markdown file
class NotePages {
  NotePages(this.taker);

  final NoteTaker taker;

  static final _meetingPath = RegExp(r'^m/([0-9a-z-]+?)(\.md)?$');

  Future<bool> answer(HttpRequest request, String rest) async {
    if (rest.isEmpty) {
      await _send(request, ContentType.html, index());
      return true;
    }
    final match = _meetingPath.firstMatch(rest);
    final meeting = match == null
        ? null
        : taker.meetings
              .where((m) => m.id == match.group(1) && m.lines.isNotEmpty)
              .firstOrNull;
    if (meeting == null || identical(meeting, taker.current)) return false;
    if (match!.group(2) != null) {
      request.response.headers.set(
        'Content-Disposition',
        'attachment; filename="${_asciiName(NoteStore.fileName(meeting))}"',
      );
      await _send(
        request,
        ContentType('text', 'markdown', charset: 'utf-8'),
        meeting.markdown(),
      );
      return true;
    }
    await _send(request, ContentType.html, page(meeting));
    return true;
  }

  static Future<void> _send(
    HttpRequest request,
    ContentType type,
    String body,
  ) async {
    final bytes = utf8.encode(body);
    request.response
      ..headers.contentType = type
      ..headers.contentLength = bytes.length;
    if (request.method != 'HEAD') request.response.add(bytes);
    await request.response.close();
  }

  String index() {
    final rows = StringBuffer();
    for (final m in taker.meetings) {
      if (identical(m, taker.current) || m.lines.isEmpty) continue;
      rows.write(
        '<li><a href="m/${m.id}">${_e(m.title)}</a>'
        '<span>${_e(Meeting.longDate(m.started))} · '
        '${_e(Meeting.minutes(m.length))}</span></li>',
      );
    }
    final list = rows.isEmpty
        ? '<p>${_e(tr('noteTaker.noMeetings', 'No meetings yet.'))}</p>'
        : '<ul class="meetings">$rows</ul>';
    return _frame(tr('noteTaker.meetings', 'Meetings'), list);
  }

  String page(Meeting m) {
    final out = StringBuffer(
      '<p class="when">${_e(Meeting.longDate(m.started))} · '
      '${_e(Meeting.minutes(m.length))}',
    );
    if (m.speakers > 0) {
      out.write(
        ' · ${_e([for (var s = 0; s < m.speakers; s++) m.speakerName(s)].join(', '))}',
      );
    }
    out.write(
      ' · <a href="${m.id}.md" download>'
      '${_e(tr('noteTaker.download', 'Markdown'))}</a></p>',
    );
    final n = m.notes;
    if (n == null) {
      out.write(
        '<p class="waiting">${_e(m.problem ?? tr('noteTaker.notesWaiting', 'Notes waiting'))}</p>',
      );
    } else {
      out.write(
        '<h2>${_e(tr('noteTaker.summary', 'Summary'))}</h2>'
        '<p>${_e(n.summary)}</p>',
      );
      if (n.actions.isNotEmpty) {
        out.write(
          '<h2>${_e(tr('noteTaker.actions', 'Actions'))}</h2><ul class="todo">',
        );
        for (final a in n.actions) {
          out.write('<li>');
          if (a.who.isNotEmpty) out.write('<b>${_e(a.who)}</b>: ');
          out.write(_e(a.what));
          if (a.when.isNotEmpty) out.write(' <em>${_e(a.when)}</em>');
          out.write('</li>');
        }
        out.write('</ul>');
      }
      void list(String heading, List<String> items) {
        if (items.isEmpty) return;
        out.write('<h2>${_e(heading)}</h2><ul>');
        for (final i in items) {
          out.write('<li>${_e(i)}</li>');
        }
        out.write('</ul>');
      }

      list(tr('noteTaker.keyPoints', 'Key points'), n.keyPoints);
      list(tr('noteTaker.decisions', 'Decisions'), n.decisions);
      list(tr('noteTaker.questions', 'Open questions'), n.questions);
    }
    out.write(
      '<details><summary>${_e(tr('noteTaker.transcript', 'Transcript'))}'
      '</summary>',
    );
    for (final turn in m.transcript().split('\n')) {
      if (turn.isNotEmpty) out.write('<p>${_e(turn)}</p>');
    }
    out.write('</details><p><a href="../">← ');
    out.write(_e(tr('noteTaker.meetings', 'Meetings')));
    out.write('</a></p>');
    return _frame(m.title, out.toString());
  }

  static String _frame(String title, String body) => '''
<!DOCTYPE html>
<html lang="${_e(L10n.instance.code)}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>${_e(title)}</title>
<style>
:root { color-scheme: light dark; --muted: #666; --accent: #2f6fde; }
@media (prefers-color-scheme: dark) { :root { --muted: #aaa; --accent: #7aa7ff; } }
body { font: 17px/1.5 system-ui, sans-serif; max-width: 46rem; margin: 0 auto; padding: 1.2rem; }
h1 { font-size: 1.6rem; margin: .2rem 0; }
h2 { font-size: 1.15rem; margin: 1.6rem 0 .4rem; }
.when, .meetings span, .waiting { color: var(--muted); }
a { color: var(--accent); }
ul.meetings { list-style: none; padding: 0; }
ul.meetings li { padding: .6rem 0; border-bottom: 1px solid #8884; }
ul.meetings span { display: block; font-size: .9rem; }
ul.todo li::marker { content: "☐  "; }
em { color: var(--accent); font-style: normal; }
details { margin-top: 1.6rem; }
summary { font-weight: 600; cursor: pointer; }
details p { margin: .5rem 0; }
</style>
</head>
<body>
<h1>${_e(title)}</h1>
$body
</body>
</html>
''';

  static String _e(String s) => const HtmlEscape().convert(s);

  /// A file name a Content-Disposition header can carry as it is.
  static String _asciiName(String name) =>
      name.replaceAll(RegExp(r'[^A-Za-z0-9 ._-]'), '_');
}
