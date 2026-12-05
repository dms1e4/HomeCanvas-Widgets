import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'package:home_canvas/app_paths.dart';
import 'package:home_canvas/services/private_file.dart';

import 'meeting.dart';
import 'note_writer.dart';

/// The note taker's settings, kept in `note_taker.json` beside the panel's
/// own — private, as the AI server's key is in it.
class NoteSettings {
  NoteSettings({
    this.server = '',
    this.key = '',
    this.model = 'qwen3.5-9b',
    this.microphone = '',
    this.wake = '',
    this.folder = '',
    List<String>? sendTo,
    this.quietMinutes = 10,
    this.longestMinutes = 180,
  }) : sendTo = sendTo ?? [];

  /// The AI server's API: "http://ai-box.local:8080/v1".
  String server;
  String key;
  String model;

  /// PipeWire's name for the microphone; empty for the default one.
  String microphone;

  /// The computer to wake, by its name in PC control, when the AI server
  /// isn't answering; empty to wait for it instead.
  String wake;

  /// Where a Markdown file of each meeting goes; empty for none.
  String folder;

  /// The phones and computers, by name, each meeting's notes are sent to
  /// once written.
  List<String> sendTo;

  /// Recording stops by itself after this long with nothing said; 0 never.
  int quietMinutes;

  /// …and after this long whatever happens: a meeting forgotten about
  /// shouldn't be recorded all night.
  int longestMinutes;

  AiServer get ai => AiServer(url: server, key: key, model: model);

  Map<String, Object?> toJson() => {
    'server': server,
    'key': key,
    'model': model,
    'microphone': microphone,
    'wake': wake,
    'folder': folder,
    'sendTo': sendTo,
    'quietMinutes': quietMinutes,
    'longestMinutes': longestMinutes,
  };

  factory NoteSettings.fromJson(Object? j) {
    if (j is! Map) return NoteSettings();
    String text(String k, [String fallback = '']) =>
        j[k] is String ? j[k] as String : fallback;
    int number(String k, int fallback) =>
        j[k] is int && (j[k] as int) >= 0 ? j[k] as int : fallback;
    return NoteSettings(
      server: text('server'),
      key: text('key'),
      model: text('model', 'qwen3.5-9b'),
      microphone: text('microphone'),
      wake: text('wake'),
      folder: text('folder'),
      sendTo: [
        if (j['sendTo'] is List)
          for (final s in j['sendTo'] as List)
            if (s is String && s.isNotEmpty) s,
      ],
      quietMinutes: number('quietMinutes', 10),
      longestMinutes: number('longestMinutes', 180),
    );
  }
}

/// The meetings, one private JSON file each in
/// `~/.local/share/homecanvas/meetings`, and the settings.
///
/// Only words are kept — what was said, by whom, and the notes. The sound
/// never reaches here.
class NoteStore {
  NoteStore({String? folder, String? settingsFile})
    // ~/.local/share/homecanvas/meetings, beside the panel's bin folder.
    : folder = folder ?? p.join(p.dirname(AppPaths.bin), 'meetings'),
      settingsFile = settingsFile ?? p.join(AppPaths.config, 'note_taker.json');

  final String folder;
  final String settingsFile;

  Future<NoteSettings> loadSettings() async {
    try {
      return NoteSettings.fromJson(
        jsonDecode(await File(settingsFile).readAsString()),
      );
    } catch (_) {
      return NoteSettings();
    }
  }

  Future<void> saveSettings(NoteSettings settings) => writePrivateFile(
    settingsFile,
    const JsonEncoder.withIndent('  ').convert(settings.toJson()),
  );

  /// Every meeting kept, the newest first.
  Future<List<Meeting>> load() async {
    final dir = Directory(folder);
    if (!await dir.exists()) return [];
    final found = <Meeting>[];
    await for (final f in dir.list()) {
      if (f is! File || !f.path.endsWith('.json')) continue;
      try {
        final m = Meeting.fromJson(jsonDecode(await f.readAsString()));
        if (m != null && p.basenameWithoutExtension(f.path) == m.id) {
          found.add(m);
        }
      } catch (e) {
        debugPrint('Note taker: could not read ${f.path}: $e');
      }
    }
    found.sort((a, b) => b.started.compareTo(a.started));
    return found;
  }

  /// Writes [m] as it is now. Writes of one meeting are done one after
  /// another, in the order asked for, so an older one finishing late can't
  /// leave the file behind the meeting.
  Future<void> save(Meeting m) {
    final path = _file(m.id), body = jsonEncode(m.toJson());
    return _inTurn(m.id, () => writePrivateFile(path, body));
  }

  Future<void> delete(Meeting m) {
    final path = _file(m.id);
    return _inTurn(m.id, () async {
      final f = File(path);
      if (await f.exists()) await f.delete();
    });
  }

  final _writing = <String, Future<void>>{};

  Future<void> _inTurn(String id, Future<void> Function() job) {
    final next = (_writing[id] ?? Future<void>.value())
        .then((_) => job())
        .catchError((Object e) => debugPrint('Note taker: $id: $e'));
    _writing[id] = next;
    unawaited(
      next.whenComplete(() {
        if (identical(_writing[id], next)) _writing.remove(id);
      }),
    );
    return next;
  }

  /// Once everything asked to be written has been.
  Future<void> flush() => Future.wait(List.of(_writing.values));

  String _file(String id) {
    if (!Meeting.idPattern.hasMatch(id)) throw ArgumentError.value(id);
    return p.join(folder, '$id.json');
  }

  /// Writes [m] as Markdown into [into], replacing the file it was written
  /// to before ([Meeting.exported]) if its title has changed since. Returns
  /// the file's path.
  static Future<String> export(Meeting m, String into) async {
    final dir = Directory(_expand(into));
    await dir.create(recursive: true);
    final path = p.join(dir.path, fileName(m));
    final before = m.exported;
    await File(path).writeAsString(m.markdown(), flush: true);
    if (before != null && before != path && p.dirname(before) == dir.path) {
      try {
        await File(before).delete();
      } catch (_) {}
    }
    m.exported = path;
    return path;
  }

  /// "2026-12-05 1032 Boiler service and the hall radiator.md": in order
  /// of time in a folder, and safe on any computer it is synced to.
  static String fileName(Meeting m) {
    final t = m.started;
    String two(int n) => n.toString().padLeft(2, '0');
    final title = m.title
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final short = title.length > 60 ? title.substring(0, 60).trim() : title;
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}${two(t.minute)} $short.md';
  }

  /// "~/Notes" as the full path.
  static String _expand(String folder) {
    // ~/.config/homecanvas, two folders down from home.
    final home = p.dirname(p.dirname(AppPaths.config));
    final f = folder.trim();
    if (f == '~') return home;
    if (f.startsWith('~/')) return p.join(home, f.substring(2));
    return f;
  }
}
