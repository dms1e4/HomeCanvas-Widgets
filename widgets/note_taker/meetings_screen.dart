import 'dart:async';

import 'package:flutter/material.dart';

import 'package:home_canvas/l10n/dates.dart';
import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/look.dart';
import 'package:home_canvas/time_format.dart';
import 'package:home_canvas/widgets/glass.dart';
import 'package:home_canvas/widgets/send_to_device.dart';

import 'meeting.dart';
import 'note_taker_service.dart';

/// The meetings, whole screen: the list down the left, and the one chosen —
/// its notes, who was there, and everything said.
class MeetingsScreen extends StatefulWidget {
  const MeetingsScreen({super.key, required this.taker, this.open});

  final NoteTaker taker;

  /// The meeting to open on; the latest when null.
  final Meeting? open;

  static Route<void> route(NoteTaker taker, [Meeting? open]) =>
      MaterialPageRoute(
        builder: (_) => MeetingsScreen(taker: taker, open: open),
      );

  @override
  State<MeetingsScreen> createState() => _MeetingsScreenState();
}

class _MeetingsScreenState extends State<MeetingsScreen> {
  late String? _openId = widget.open?.id;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.taker,
      builder: (context, _) {
        final all = [
          for (final m in widget.taker.meetings)
            if (!identical(m, widget.taker.current)) m,
        ];
        final open =
            all.where((m) => m.id == _openId).firstOrNull ?? all.firstOrNull;
        return ModernScaffold(
          header: ScreenHeader(
            onBack: () => Navigator.of(context).maybePop(),
            title: open?.title ?? tr('noteTaker.meetings', 'Meetings'),
            subtitle: open == null
                ? null
                : '${Meeting.longDate(open.started)} · '
                      '${Meeting.minutes(open.length)}',
            trailing: open == null ? null : _actions(context, open),
          ),
          body: all.isEmpty
              ? Center(
                  child: Text(
                    tr('noteTaker.noMeetings', 'No meetings yet.'),
                    style: TextStyle(
                      color: context.look.textSecondary,
                      fontSize: 24,
                    ),
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.fromLTRB(40, 8, 40, 24),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 420,
                        child: _list(context, all, open),
                      ),
                      const SizedBox(width: 24),
                      Expanded(child: _MeetingView(
                        key: ValueKey(open!.id),
                        taker: widget.taker,
                        meeting: open,
                      )),
                    ],
                  ),
                ),
        );
      },
    );
  }

  Widget _actions(BuildContext context, Meeting m) {
    final taker = widget.taker;
    final page = taker.pageOf(m);
    final busy = taker.doing(m) != null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (page != null && m.notes != null) ...[
          SendToDeviceButton(
            url: page,
            title: m.title,
            from: tr('noteTaker.name', 'Note taker'),
          ),
          const SizedBox(width: 12),
        ],
        GlassIconButton(
          icon: Icons.auto_awesome_rounded,
          tooltip: m.notes == null
              ? tr('noteTaker.writeNow', 'Write the notes')
              : tr('noteTaker.writeAgain', 'Write the notes again'),
          onPressed: busy ? null : () => unawaited(taker.write(m)),
        ),
        const SizedBox(width: 12),
        GlassIconButton(
          icon: Icons.delete_outline_rounded,
          tooltip: tr('noteTaker.delete', 'Delete'),
          onPressed: busy ? null : () => _delete(context, m),
        ),
      ],
    );
  }

  Future<void> _delete(BuildContext context, Meeting m) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('noteTaker.deleteTitle', 'Delete this meeting?')),
        content: Text(
          tr(
            'noteTaker.deleteBody',
            'Its notes and transcript go from the panel. A Markdown file '
                'already written to a folder stays there.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(tr('settings.cancel', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(tr('noteTaker.delete', 'Delete')),
          ),
        ],
      ),
    );
    if (sure == true) await widget.taker.delete(m);
  }

  Widget _list(BuildContext context, List<Meeting> all, Meeting? open) {
    final look = context.look;
    return Glass(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: ListView(
        children: [
          for (final m in all)
            ListTile(
              selected: identical(m, open),
              selectedTileColor: look.accent.withValues(alpha: 0.14),
              title: Text(
                m.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: look.textPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                [
                  '${weekdayDayMonth(m.started)} ${hhmm(m.started)}',
                  Meeting.minutes(m.length),
                  if (widget.taker.doing(m) case final doing?)
                    doing
                  else if (m.stage == MeetingStage.waiting)
                    tr('noteTaker.notesWaiting', 'Notes waiting'),
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: look.textSecondary, fontSize: 16),
              ),
              onTap: () => setState(() => _openId = m.id),
            ),
        ],
      ),
    );
  }
}

/// One meeting: who spoke, the notes, and the transcript.
class _MeetingView extends StatelessWidget {
  const _MeetingView({super.key, required this.taker, required this.meeting});

  final NoteTaker taker;
  final Meeting meeting;

  @override
  Widget build(BuildContext context) {
    final look = context.look;
    final m = meeting;
    final n = m.notes;
    final doing = taker.doing(m);
    final heading = TextStyle(
      color: look.textPrimary,
      fontSize: 24,
      fontWeight: FontWeight.w700,
    );
    final body = TextStyle(color: look.textPrimary, fontSize: 20, height: 1.4);
    final muted = TextStyle(color: look.textSecondary, fontSize: 18);

    Widget section(String title, List<Widget> children) => Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Glass(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: heading),
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      ),
    );

    Widget bullets(List<String> items) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final i in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text('•  $i', style: body),
          ),
      ],
    );

    return ListView(
      children: [
        if (m.speakers > 0) _Speakers(taker: taker, meeting: m),
        if (doing != null || m.stage == MeetingStage.waiting || !m.complete)
          Padding(
            padding: const EdgeInsets.only(bottom: 20),
            child: Row(
              children: [
                if (doing != null) ...[
                  const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                  const SizedBox(width: 14),
                ],
                Expanded(
                  child: Text(
                    [
                      doing ??
                          (m.stage == MeetingStage.waiting
                              ? m.problem ??
                                    tr('noteTaker.notesWaiting', 'Notes waiting')
                              : null),
                      if (!m.complete)
                        tr(
                          'noteTaker.incomplete',
                          'The recording stopped partway; this is what was '
                              'heard until then.',
                        ),
                    ].whereType<String>().join(' '),
                    style: muted,
                  ),
                ),
              ],
            ),
          ),
        if (n != null) ...[
          section(tr('noteTaker.summary', 'Summary'), [
            Text(n.summary, style: body),
          ]),
          if (n.actions.isNotEmpty)
            section(tr('noteTaker.actions', 'Actions'), [
              for (final a in n.actions)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.check_box_outline_blank_rounded,
                        color: look.accent,
                        size: 24,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              if (a.who.isNotEmpty)
                                TextSpan(
                                  text: '${a.who}: ',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              TextSpan(text: a.what),
                              if (a.when.isNotEmpty)
                                TextSpan(
                                  text: '  ${a.when}',
                                  style: TextStyle(color: look.accent),
                                ),
                            ],
                          ),
                          style: body,
                        ),
                      ),
                    ],
                  ),
                ),
            ]),
          if (n.keyPoints.isNotEmpty)
            section(tr('noteTaker.keyPoints', 'Key points'), [
              bullets(n.keyPoints),
            ]),
          if (n.decisions.isNotEmpty)
            section(tr('noteTaker.decisions', 'Decisions'), [
              bullets(n.decisions),
            ]),
          if (n.questions.isNotEmpty)
            section(tr('noteTaker.questions', 'Open questions'), [
              bullets(n.questions),
            ]),
        ],
        section(tr('noteTaker.transcript', 'Transcript'), [
          for (final turn in m.transcript().split('\n'))
            if (turn.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(turn, style: body.copyWith(fontSize: 18)),
              ),
        ]),
      ],
    );
  }
}

/// The voices, each to be given its name.
class _Speakers extends StatelessWidget {
  const _Speakers({required this.taker, required this.meeting});

  final NoteTaker taker;
  final Meeting meeting;

  @override
  Widget build(BuildContext context) {
    final look = context.look;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            tr('noteTaker.whoSpoke', 'Who spoke:'),
            style: TextStyle(color: look.textSecondary, fontSize: 18),
          ),
          for (var s = 0; s < meeting.speakers; s++)
            ActionChip(
              avatar: const Icon(Icons.edit_rounded, size: 18),
              label: Text(
                meeting.speakerName(s),
                style: const TextStyle(fontSize: 18),
              ),
              onPressed: () => _rename(context, s),
            ),
        ],
      ),
    );
  }

  Future<void> _rename(BuildContext context, int speaker) async {
    final field = TextEditingController(text: meeting.names[speaker] ?? '');
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          tr('noteTaker.renameTitle', 'Who is {speaker}?', {
            'speaker': tr('noteTaker.speaker', 'Speaker {n}', {
              'n': '${speaker + 1}',
            }),
          }),
        ),
        content: TextField(
          controller: field,
          autofocus: true,
          decoration: InputDecoration(
            hintText: tr('noteTaker.renameHint', 'Their name'),
          ),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('settings.cancel', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(field.text),
            child: Text(tr('settings.save', 'Save')),
          ),
        ],
      ),
    );
    field.dispose();
    if (name != null) await taker.rename(meeting, speaker, name);
  }
}
