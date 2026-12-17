import 'dart:convert';
import 'dart:io';

import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/services/meeting_recorder.dart';

import 'meeting.dart';
import 'note_store.dart';
import 'note_taker_service.dart';

/// The meetings as web pages on the panel's address, for a phone or a
/// computer at home: what "Send to…" sends, and somewhere to copy the
/// notes from. Reading only, like every add-on page.
///
///     /addon/note_taker/              every meeting, and the one being
///                                     recorded, kept up to date as it goes
///     /addon/note_taker/live.json     what that page shows, as JSON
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
    if (rest == 'live.json') {
      request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      await _send(request, ContentType.json, jsonEncode(live()));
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

  /// Where things are now: the meeting being recorded, what it has heard
  /// so far, and every meeting with how far its notes have got.
  Map<String, Object?> live() {
    final recorder = taker.recorder;
    final current = taker.current;
    String clock(double seconds) {
      final s = seconds.floor();
      String two(int n) => n.toString().padLeft(2, '0');
      return s >= 3600
          ? '${s ~/ 3600}:${two(s ~/ 60 % 60)}:${two(s % 60)}'
          : '${two(s ~/ 60)}:${two(s % 60)}';
    }

    final heard = current == null ? const <HeardLine>[] : recorder.lines;
    return {
      'recording': current != null,
      'state': recorder.state.name,
      'elapsed': current == null ? 0 : recorder.elapsed.inSeconds,
      'level': current == null ? 0 : recorder.level,
      'heard': heard.length,
      'live': [
        for (final l in heard.skip(heard.length > 60 ? heard.length - 60 : 0))
          {'at': clock(l.start), 'text': l.text},
      ],
      'meetings': [
        for (final m in taker.meetings)
          if (!identical(m, current) && m.lines.isNotEmpty)
            {
              'id': m.id,
              'title': m.title,
              'when': Meeting.longDate(m.started),
              'length': Meeting.minutes(m.length),
              'stage': m.stage.name,
              'doing': taker.doing(m),
              'problem': m.problem,
              'summary': m.notes?.summary,
              'actions': m.notes?.actions.length ?? 0,
            },
      ],
    };
  }

  /// Every meeting, and the one being recorded: drawn in the page from
  /// [live], asked for again every two seconds, so it can be left open to
  /// watch a meeting being heard and its notes being written.
  String index() {
    final words = jsonEncode({
      'recording': tr('noteTaker.liveRecording', 'Recording'),
      'heard': tr('noteTaker.liveHeard', '{n} things said so far'),
      'idle': tr('noteTaker.liveIdle', 'Not recording. Start a meeting on the panel: the tile, the StreamerDeck key, or “hey canvas, take notes”.'),
      'writing': tr('noteTaker.liveWriting', 'Writing the notes…'),
      'waiting': tr('noteTaker.liveWaiting', 'Waiting for the AI'),
      'done': tr('noteTaker.liveDone', 'Notes written'),
      'actions': tr('noteTaker.liveActions', '{n} to do'),
      'none': tr('noteTaker.noMeetings', 'No meetings yet.'),
      'lost': tr('noteTaker.liveLost', 'Can’t reach the panel; trying again…'),
      'nothing': tr('noteTaker.liveNothing', 'Listening… nothing said yet.'),
    });
    return _frame(tr('noteTaker.meetings', 'Meetings'), '''
<section id="now" class="now"></section>
<ol id="live" class="live"></ol>
<ul id="meetings" class="meetings"></ul>
<script>
const W = $words;
const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
const clock = s => { const m = Math.floor(s / 60), r = s % 60; return (m >= 60 ? Math.floor(m / 60) + ':' + String(m % 60).padStart(2, '0') : String(m).padStart(2, '0')) + ':' + String(r).padStart(2, '0'); };
let follow = true;
addEventListener('scroll', () => { follow = innerHeight + scrollY >= document.body.scrollHeight - 40; });
async function tick() {
  let d;
  try {
    const r = await fetch('live.json', {cache: 'no-store'});
    // Signed out since the page was opened: the panel asks it to sign in.
    if (r.status === 401) return location.reload();
    d = await r.json();
  }
  catch (_) { document.getElementById('now').replaceChildren(el('p', 'muted', W.lost)); return; }
  const now = document.getElementById('now');
  if (d.recording) {
    const head = el('p', 'rec');
    head.append(el('span', 'dot'), el('b', null, W.recording + ' ' + clock(d.elapsed)), el('span', 'muted', ' · ' + W.heard.replace('{n}', d.heard)));
    const meter = el('div', 'meter'); const bar = el('div'); bar.style.width = Math.round(d.level * 100) + '%'; meter.append(bar);
    now.replaceChildren(head, meter);
  } else {
    now.replaceChildren(el('p', 'muted', W.idle));
  }
  const live = document.getElementById('live');
  live.replaceChildren(...(d.recording ? (d.live.length ? d.live.map(l => { const li = el('li'); li.append(el('span', 'at', l.at), document.createTextNode(l.text)); return li; }) : [el('li', 'muted', W.nothing)]) : []));
  const list = document.getElementById('meetings');
  list.replaceChildren(...(d.meetings.length ? d.meetings.map(m => {
    const li = el('li'); const a = el('a', null, m.title); a.href = 'm/' + m.id; li.append(a);
    const state = m.stage === 'done' ? W.done + (m.actions ? ' · ' + W.actions.replace('{n}', m.actions) : '') : m.stage === 'writing' ? (m.doing || W.writing) : (m.problem || m.doing || W.waiting);
    li.append(el('span', 'stage ' + m.stage, state), el('span', null, m.when + ' · ' + m.length));
    if (m.summary) li.append(el('p', 'summary', m.summary));
    return li;
  }) : [el('li', 'muted', W.none)]));
  if (d.recording && follow) scrollTo(0, document.body.scrollHeight);
}
tick(); setInterval(tick, 2000);
</script>''');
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
    return _frame(m.title, out.toString(), refresh: n == null);
  }

  static String _frame(String title, String body, {bool refresh = false}) => '''
<!DOCTYPE html>
<html lang="${_e(L10n.instance.code)}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
${refresh ? '<meta http-equiv="refresh" content="5">' : ''}
<title>${_e(tr('web.common.tabTitle', 'HomeCanvas: {page}', {'page': title}))}</title>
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
.muted { color: var(--muted); }
.now .rec { font-size: 1.2rem; margin: .4rem 0; }
.now .dot { display: inline-block; width: .75rem; height: .75rem; border-radius: 50%; background: #e0403a; margin-right: .5rem; animation: pulse 1.4s infinite; }
@keyframes pulse { 50% { opacity: .25; } }
.meter { height: .35rem; background: #8883; border-radius: .2rem; overflow: hidden; }
.meter div { height: 100%; background: #e0403a; transition: width .3s; }
ol.live { list-style: none; padding: 0; margin: 1rem 0 2rem; }
ol.live li { padding: .25rem 0; }
ol.live .at { color: var(--muted); font-variant-numeric: tabular-nums; margin-right: .6rem; }
ul.meetings .stage { display: inline-block; margin: 0 .6rem; font-size: .9rem; }
ul.meetings .stage.writing, ul.meetings .stage.waiting { color: #d08a00; }
ul.meetings .stage.done { color: #2e9a50; }
ul.meetings .summary { margin: .3rem 0 0; font-size: .95rem; }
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
