import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:home_canvas/services/meeting_recorder.dart';

import 'meeting.dart';

/// Where the AI is: an OpenAI-style server on the home network — LocalAI,
/// Ollama, LM Studio, llama.cpp's own — and which of its models writes.
class AiServer {
  const AiServer({required this.url, this.key = '', required this.model});

  /// Its API's address, ending /v1: "http://ai-box.local:8080/v1".
  final String url;

  /// What it wants as "Authorization: Bearer …"; empty for none.
  final String key;

  /// "qwen3.5-9b".
  final String model;

  bool get isSet => url.trim().isNotEmpty && model.trim().isNotEmpty;

  Uri endpoint(String path) {
    var base = url.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return Uri.parse('$base/$path');
  }
}

/// Whether the server answered, and had the model.
enum AiCheck {
  ready,

  /// It answered, but has no model by that name.
  noModel,

  /// It turned the key away.
  refused,

  /// Nothing answered: off, asleep, or the wrong address.
  unreachable,
}

/// Something the AI could not do, said so it can be shown.
class AiProblem implements Exception {
  const AiProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Asks the AI for notes of a meeting.
///
/// The transcript goes to the server and the notes come back; nothing else
/// is sent, and nothing to anywhere but the server set. A meeting longer
/// than the model can read at once — about two hours — is written up a part
/// at a time, and the parts' notes put together after.
class NoteWriter {
  NoteWriter(this.server, {HttpClient Function()? client})
    : _client = client ?? HttpClient.new;

  final AiServer server;
  final HttpClient Function() _client;

  /// About how much transcript goes in one request: some 15,000 tokens,
  /// half of the 32k the model is loaded with, leaving room for the notes.
  static const partLength = 60000;

  /// Whether the server is there, with the model.
  Future<AiCheck> check() async {
    if (!server.isSet) return AiCheck.unreachable;
    final client = _client()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client
          .getUrl(server.endpoint('models'))
          .timeout(const Duration(seconds: 8));
      _authorise(request);
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode == 401 || response.statusCode == 403) {
        return AiCheck.refused;
      }
      if (response.statusCode != 200) return AiCheck.unreachable;
      final data = jsonDecode(body);
      final models = data is Map && data['data'] is List
          ? [
              for (final m in data['data'] as List)
                if (m is Map) '${m['id']}',
            ]
          : const <String>[];
      return models.contains(server.model.trim())
          ? AiCheck.ready
          : AiCheck.noModel;
    } catch (_) {
      return AiCheck.unreachable;
    } finally {
      client.close(force: true);
    }
  }

  /// The notes of [meeting], from what was said in it.
  Future<MeetingNotes> write(Meeting meeting) async {
    if (meeting.lines.isEmpty) {
      throw const AiProblem('Nothing was heard, so there is nothing to note.');
    }
    final parts = split(meeting.lines);
    if (parts.length == 1) {
      return _ask(_noteSystem, _meetingPrompt(meeting, meeting.transcript()));
    }
    final notes = <MeetingNotes>[];
    for (var i = 0; i < parts.length; i++) {
      final part = meeting.transcript(only: parts[i]);
      notes.add(
        await _ask(
          _noteSystem,
          '${_meetingPrompt(meeting, part)}\n\n(This is part ${i + 1} of '
          '${parts.length} of the meeting.)',
        ),
      );
    }
    return _ask(_joinSystem, [
      'Notes of the ${parts.length} parts of one meeting, in order:',
      for (var i = 0; i < notes.length; i++)
        'Part ${i + 1}:\n${jsonEncode(notes[i].toJson())}',
    ].join('\n\n'));
  }

  /// [lines] in parts of no more than [partLength] characters each, broken
  /// between lines.
  static List<List<HeardLine>> split(List<HeardLine> lines) {
    final parts = <List<HeardLine>>[[]];
    var length = 0;
    for (final line in lines) {
      final more = line.text.length + 24;
      if (length + more > partLength && parts.last.isNotEmpty) {
        parts.add([]);
        length = 0;
      }
      parts.last.add(line);
      length += more;
    }
    return parts;
  }

  static String _meetingPrompt(Meeting meeting, String transcript) {
    final voices = meeting.speakers > 1
        ? 'Voices told apart: ${meeting.speakers}. The labels come from '
              'telling voices apart by sound and are sometimes wrong.'
        : 'The voices were not told apart.';
    // The week after it, written out: models count days badly.
    final day = meeting.started;
    final ahead = [
      for (var i = 1; i <= 7; i++)
        Meeting.englishDay(DateTime(day.year, day.month, day.day + i)),
    ].join(', ');
    return 'The meeting began on ${Meeting.englishDate(meeting.started)} and '
        'lasted ${(meeting.length.inSeconds / 60).round()} minutes. $voices '
        'The days after it: $ahead.\n\n'
        'Transcript:\n$transcript';
  }

  Future<MeetingNotes> _ask(String system, String user) async {
    final client = _client()..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.postUrl(server.endpoint('chat/completions'));
      _authorise(request);
      request.headers.contentType = ContentType.json;
      request.add(
        utf8.encode(
          jsonEncode({
            'model': server.model.trim(),
            'temperature': 0.2,
            // Notes of even a long meeting are a few hundred words. A model
            // held to JSON can get stuck writing spaces; without a cap it
            // goes on until its context is full, which takes many minutes.
            'max_tokens': 3000,
            'messages': [
              {'role': 'system', 'content': system},
              {'role': 'user', 'content': user},
            ],
            // No response_format: llama.cpp held to a JSON grammar can
            // write the notes and then spaces until it is cut off. Asked for
            // JSON in the prompt, the model writes it and stops; [notesIn]
            // takes it from whatever is round it.
            // Notes, not a chain of thought: models that think first are
            // asked not to, in the ways the local servers understand.
            'chat_template_kwargs': {'enable_thinking': false},
            'reasoning_effort': 'none',
          }),
        ),
      );
      // A long meeting on a slow model takes a while; a server that has
      // gone quiet for this long has gone.
      final response = await request.close().timeout(
        const Duration(minutes: 15),
      );
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(minutes: 15));
      if (response.statusCode != 200) {
        throw AiProblem(
          'The AI server said ${response.statusCode}: ${_shortError(body)}',
        );
      }
      final notes = MeetingNotes.fromJson(notesIn(_content(body)));
      if (notes == null) {
        throw const AiProblem("The AI's answer had no notes in it.");
      }
      return notes;
    } on AiProblem {
      rethrow;
    } on TimeoutException {
      throw const AiProblem('The AI server took too long to answer.');
    } on SocketException {
      throw const AiProblem("The AI server isn't answering.");
    } on HttpException catch (e) {
      throw AiProblem('The AI server went away: ${e.message}');
    } finally {
      client.close(force: true);
    }
  }

  void _authorise(HttpClientRequest request) {
    final key = server.key.trim();
    if (key.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
    }
  }

  static String _content(String body) {
    final Object? data;
    try {
      data = jsonDecode(body);
    } catch (_) {
      throw const AiProblem("The AI server's answer wasn't JSON.");
    }
    final choices = data is Map ? data['choices'] : null;
    final first = choices is List && choices.isNotEmpty ? choices.first : null;
    final message = first is Map ? first['message'] : null;
    final content = message is Map ? message['content'] : null;
    if (first is Map && first['finish_reason'] == 'length') {
      throw const AiProblem("The AI's answer ran on too long; it will be asked again.");
    }
    if (content is! String) {
      throw const AiProblem("The AI server's answer had nothing in it.");
    }
    return content;
  }

  static String _shortError(String body) {
    try {
      final data = jsonDecode(body);
      final error = data is Map ? data['error'] : null;
      final message = error is Map ? error['message'] : error;
      if (message is String && message.isNotEmpty) return message;
    } catch (_) {}
    return body.length > 200 ? '${body.substring(0, 200)}…' : body;
  }

  /// The notes in what a model wrote: JSON, perhaps in a code fence or after
  /// some thinking it was asked not to do.
  static Object? notesIn(String content) {
    var text = content.replaceAll(
      RegExp(r'<think>.*?</think>', dotAll: true),
      '',
    );
    final start = text.indexOf('{'), end = text.lastIndexOf('}');
    if (start < 0 || end <= start) return null;
    text = text.substring(start, end + 1);
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }

  /// What the notes must look like, for servers that hold a model to it.
  static const notesSchema = {
    'type': 'object',
    'additionalProperties': false,
    'required': [
      'title',
      'summary',
      'key_points',
      'decisions',
      'actions',
      'questions',
    ],
    'properties': {
      'title': {'type': 'string'},
      'summary': {'type': 'string'},
      'key_points': {
        'type': 'array',
        'items': {'type': 'string'},
      },
      'decisions': {
        'type': 'array',
        'items': {'type': 'string'},
      },
      'actions': {
        'type': 'array',
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'required': ['who', 'what', 'when'],
          'properties': {
            'who': {'type': 'string'},
            'what': {'type': 'string'},
            'when': {'type': 'string'},
          },
        },
      },
      'questions': {
        'type': 'array',
        'items': {'type': 'string'},
      },
    },
  };

  static const _noteSystem = '''
You take the notes of a meeting, from a transcript made by speech recognition on a panel in someone's home. It has mistakes: misheard words, missing punctuation, and speaker labels that are sometimes wrong. Write in British English, plainly, as a careful colleague would.

Answer with JSON only, in this shape:
- "title": short and particular, at most eight words, no date ("Boiler service and the hall radiator").
- "summary": two to four sentences: what the meeting was about and where it ended up.
- "key_points": the main things discussed, one sentence each, the most important first; three to eight of them, fewer for a short meeting.
- "decisions": what was agreed or decided. Empty if nothing was.
- "actions": everything someone said they or another would do. "who": the person's name if it is said, otherwise the speaker label as written in the transcript ("Speaker 2"), or "" if it isn't clear; "what": the task, starting with a verb; "when": the time or day if one was given, as said; for one said relative to the meeting ("tomorrow", "on Monday", "next week"), add the date in brackets, worked out from when the meeting began: "Monday (7 December)"; otherwise "".
- "questions": what was left open, or someone has to find out. Empty if nothing was.

Only write down what was said. Never invent names, numbers, dates or decisions. Put obvious mishearings right only where the meaning is clear. If the transcript is too short or empty to make notes of, say so in the summary and leave the lists empty.''';

  static const _joinSystem = '''
You are given the notes of the consecutive parts of one meeting, each as JSON. Put them together into one set of notes for the whole meeting, in British English, in the same JSON shape: "title", "summary" (two to four sentences for the whole meeting), "key_points", "decisions", "actions" (each with "who", "what" and "when") and "questions". Merge repeats, keep every action and decision, and drop a question that a later part answered. Only use what is in the parts' notes. Answer with JSON only.''';
}
