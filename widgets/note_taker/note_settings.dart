import 'dart:async';

import 'package:flutter/material.dart';

import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/look.dart';
import 'package:home_canvas/services/meeting_recorder.dart';

import 'note_store.dart';
import 'note_taker_service.dart';
import 'note_writer.dart';

/// The note taker's section of Settings: one line of each thing set, and
/// a dialog to change them.
class NoteSettingsSection extends StatelessWidget {
  const NoteSettingsSection({super.key, required this.taker});

  final NoteTaker taker;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: taker,
      builder: (context, _) {
        final s = taker.settings;
        final pages = taker.pagesAddress?.call();
        return Column(
          children: [
            ListTile(
              leading: const Icon(Icons.auto_awesome_rounded),
              title: Text(tr('noteTaker.aiServer', 'AI server')),
              subtitle: Text(
                s.ai.isSet
                    ? '${s.server} · ${s.model}'
                    : tr('noteTaker.aiServerUnset', 'Not set yet'),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(context),
            ),
            ListTile(
              leading: const Icon(Icons.tune_rounded),
              title: Text(tr('noteTaker.recordingSettings', 'Recording')),
              subtitle: Text(
                [
                  if (s.wake.isNotEmpty)
                    tr('noteTaker.wakes', 'wakes {name}', {'name': s.wake}),
                  if (s.folder.isNotEmpty)
                    tr('noteTaker.writesTo', 'Markdown to {folder}', {
                      'folder': s.folder,
                    }),
                  if (s.sendTo.isNotEmpty)
                    tr('noteTaker.sendsTo', 'sent to {names}', {
                      'names': s.sendTo.join(', '),
                    }),
                  if (s.quietMinutes > 0)
                    tr('noteTaker.stopsQuiet', 'stops after {n} quiet min', {
                      'n': '${s.quietMinutes}',
                    }),
                ].join(' · '),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(context),
            ),
            ListTile(
              leading: const Icon(Icons.public_rounded),
              title: Text(tr('noteTaker.onTheWeb', 'Meetings on the web')),
              subtitle: Text(
                pages ??
                    tr(
                      'noteTaker.noWeb',
                      'Switch the dashboard editor on to read meetings '
                          'from a phone or computer at home.',
                    ),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _open(BuildContext context) => showDialog<void>(
    context: context,
    builder: (_) => _SettingsDialog(taker: taker),
  );
}

class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog({required this.taker});

  final NoteTaker taker;

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late final NoteSettings _s = NoteSettings.fromJson(
    widget.taker.settings.toJson(),
  );
  late final _server = TextEditingController(text: _s.server);
  late final _key = TextEditingController(text: _s.key);
  late final _model = TextEditingController(text: _s.model);
  late final _folder = TextEditingController(text: _s.folder);
  List<Microphone> _mics = const [];
  String? _checked;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      MeetingRecorder.microphones().then((m) {
        if (mounted) setState(() => _mics = m);
      }),
    );
  }

  @override
  void dispose() {
    _server.dispose();
    _key.dispose();
    _model.dispose();
    _folder.dispose();
    super.dispose();
  }

  void _take() {
    _s
      ..server = _server.text.trim()
      ..key = _key.text.trim()
      ..model = _model.text.trim()
      ..folder = _folder.text.trim();
  }

  Future<void> _check() async {
    _take();
    setState(() {
      _checking = true;
      _checked = null;
    });
    final found = await NoteWriter(_s.ai).check();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _checked = switch (found) {
        AiCheck.ready => tr('noteTaker.checkReady', 'It answered, with {model}.', {
          'model': _s.model,
        }),
        AiCheck.noModel => tr(
          'noteTaker.noModel',
          'The AI server has no model called {model}.',
          {'model': _s.model},
        ),
        AiCheck.refused => tr(
          'noteTaker.refused',
          'The AI server turned the key away.',
        ),
        AiCheck.unreachable => tr(
          'noteTaker.checkNothing',
          'Nothing answered there.',
        ),
      };
    });
  }

  Future<void> _save() async {
    _take();
    final navigator = Navigator.of(context);
    await widget.taker.saveSettings(_s);
    if (mounted) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final look = context.look;
    final secondary = TextStyle(color: look.textSecondary, fontSize: 14);
    final computers = widget.taker.power?.call()?.names ?? const <String>[];
    final devices = [
      for (final d in widget.taker.channel?.devices ?? const []) d.label,
    ];
    final canSend = widget.taker.pagesAddress?.call() != null;

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          color: look.textPrimary,
          fontSize: 17,
          fontWeight: FontWeight.w700,
        ),
      ),
    );

    return AlertDialog(
      title: Text(tr('noteTaker.name', 'Note taker')),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr(
                  'noteTaker.aiHelp',
                  'What is said is written down here on the panel. The '
                      'transcript then goes to an AI server on your network '
                      '— LocalAI, Ollama, LM Studio — for the notes; '
                      'nothing goes anywhere else.',
                ),
                style: secondary,
              ),
              heading(tr('noteTaker.aiServer', 'AI server')),
              TextField(
                controller: _server,
                decoration: InputDecoration(
                  labelText: tr('noteTaker.serverAddress', 'Address'),
                  hintText: 'http://192.0.2.20:8080/v1',
                ),
              ),
              TextField(
                controller: _key,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: tr('noteTaker.serverKey', 'API key (if it has one)'),
                ),
              ),
              TextField(
                controller: _model,
                decoration: InputDecoration(
                  labelText: tr('noteTaker.model', 'Model'),
                  hintText: 'qwen3.5-9b',
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton(
                    onPressed: _checking ? null : _check,
                    child: Text(tr('noteTaker.check', 'Try it')),
                  ),
                  const SizedBox(width: 12),
                  if (_checking)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  if (_checked != null)
                    Expanded(child: Text(_checked!, style: secondary)),
                ],
              ),
              heading(tr('noteTaker.whenAsleep', 'When its computer is asleep')),
              if (computers.isEmpty)
                Text(
                  tr(
                    'noteTaker.wakeNeedsPc',
                    'With the PC control add-on, the panel can wake the '
                        'computer the AI runs on. Without it, the notes wait '
                        'until the computer is on.',
                  ),
                  style: secondary,
                )
              else
                DropdownButton<String>(
                  isExpanded: true,
                  value: computers.contains(_s.wake) ? _s.wake : '',
                  items: [
                    DropdownMenuItem(
                      value: '',
                      child: Text(
                        tr('noteTaker.dontWake', 'Wait for it to be on'),
                      ),
                    ),
                    for (final c in computers)
                      DropdownMenuItem(
                        value: c,
                        child: Text(
                          tr('noteTaker.wakeIt', 'Wake {name}', {'name': c}),
                        ),
                      ),
                  ],
                  onChanged: (v) => setState(() => _s.wake = v ?? ''),
                ),
              heading(tr('noteTaker.microphone', 'Microphone')),
              DropdownButton<String>(
                isExpanded: true,
                value: _mics.any((m) => m.name == _s.microphone)
                    ? _s.microphone
                    : '',
                items: [
                  DropdownMenuItem(
                    value: '',
                    child: Text(
                      tr('noteTaker.defaultMic', 'The default ({name})', {
                        'name':
                            _mics.where((m) => m.isDefault).firstOrNull
                                ?.description ??
                            '…',
                      }),
                    ),
                  ),
                  for (final m in _mics)
                    DropdownMenuItem(value: m.name, child: Text(m.description)),
                ],
                onChanged: (v) => setState(() => _s.microphone = v ?? ''),
              ),
              heading(tr('noteTaker.stopBy', 'Stop by itself')),
              Row(
                children: [
                  Expanded(
                    child: DropdownButton<int>(
                      isExpanded: true,
                      value: const [0, 5, 10, 15, 30].contains(_s.quietMinutes)
                          ? _s.quietMinutes
                          : 10,
                      items: [
                        for (final n in const [5, 10, 15, 30])
                          DropdownMenuItem(
                            value: n,
                            child: Text(
                              tr('noteTaker.quietFor', 'After {n} quiet minutes', {
                                'n': '$n',
                              }),
                            ),
                          ),
                        DropdownMenuItem(
                          value: 0,
                          child: Text(tr('noteTaker.neverQuiet', 'Not when quiet')),
                        ),
                      ],
                      onChanged: (v) => setState(() => _s.quietMinutes = v ?? 10),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: DropdownButton<int>(
                      isExpanded: true,
                      value: const [60, 120, 180, 240].contains(_s.longestMinutes)
                          ? _s.longestMinutes
                          : 180,
                      items: [
                        for (final n in const [60, 120, 180, 240])
                          DropdownMenuItem(
                            value: n,
                            child: Text(
                              tr('noteTaker.longest', 'At {n} hours at most', {
                                'n': '${n ~/ 60}',
                              }),
                            ),
                          ),
                      ],
                      onChanged: (v) =>
                          setState(() => _s.longestMinutes = v ?? 180),
                    ),
                  ),
                ],
              ),
              heading(tr('noteTaker.afterwards', 'Once the notes are written')),
              TextField(
                controller: _folder,
                decoration: InputDecoration(
                  labelText: tr(
                    'noteTaker.folder',
                    'Write a Markdown file into this folder on the panel',
                  ),
                  hintText: '~/Notes/Meetings',
                ),
              ),
              const SizedBox(height: 8),
              if (devices.isEmpty || !canSend)
                Text(
                  !canSend
                      ? tr(
                          'noteTaker.sendNeedsWeb',
                          'To send notes to a phone or computer, switch the '
                              'dashboard editor on.',
                        )
                      : tr(
                          'noteTaker.sendNeedsDevices',
                          'Paired phones and computers can be sent the notes '
                              'too.',
                        ),
                  style: secondary,
                )
              else
                for (final d in devices)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _s.sendTo.contains(d),
                    title: Text(
                      tr('noteTaker.sendTo', 'Send them to {name}', {'name': d}),
                    ),
                    onChanged: (on) => setState(() {
                      _s.sendTo.remove(d);
                      if (on == true) _s.sendTo.add(d);
                    }),
                  ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('settings.cancel', 'Cancel')),
        ),
        FilledButton(
          onPressed: _save,
          child: Text(tr('settings.save', 'Save')),
        ),
      ],
    );
  }
}
