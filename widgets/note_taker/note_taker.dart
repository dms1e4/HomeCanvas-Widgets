import 'dart:async';

import 'package:home_canvas/addons/addon_host.dart';
import 'package:home_canvas/dashboard/widget_registry.dart';
import 'package:home_canvas/l10n/l10n.dart';
import 'package:home_canvas/services/computer_power.dart';
import 'package:home_canvas/services/device_channel.dart';
import 'package:home_canvas/services/meeting_recorder.dart';

import 'note_pages.dart';
import 'note_settings.dart';
import 'note_store.dart';
import 'note_taker_service.dart';
import 'note_tile.dart';
import 'note_voice.dart';

/// The note taker: a meeting recorded on the panel, written down as it is
/// said, and made into notes — a summary, what was decided, who is to do
/// what — by an AI on your own network.
///
/// The listening is the panel's (`MeetingRecorder`, the voice control's
/// speech engine, on the Pi); the sound is never kept. The notes are
/// written by an OpenAI-style server at home — LocalAI, Ollama, LM Studio —
/// whose computer PC control can wake if it is asleep.
final widgetTypes = <DashboardWidgetType>[noteTakerWidgetType];

final noteTakerWidgetType = DashboardWidgetType(
  type: 'note_taker',
  name: 'Note taker',
  description:
      'Records a meeting with the panel’s microphone and has your own AI '
      'write the notes: a summary, decisions and who is to do what.',
  glyph: '🎙️',
  category: WidgetCategory.house,
  defaultWidth: 3,
  defaultHeight: 2,
  fitsItself: true,
  preview: const [
    PreviewLine('🎙️  Take notes', scale: 0.15, accent: true, centre: true),
    PreviewLine('Boiler service', scale: 0.11, centre: true),
    PreviewLine('10:32 · 24 min · 2 to do', scale: 0.09, muted: true, centre: true),
  ],
  build: (context, w) => NoteTile(w: w),
);

/// The note taker, once the app has started this add-on.
NoteTaker? noteTaker;

void start(AddonHost host) {
  // An app from before the panel could record meetings has none.
  final recorder = host.find<MeetingRecorder>();
  if (recorder == null) return;
  final store = NoteStore();
  final taker = NoteTaker(
    recorder: recorder,
    store: store,
    settings: NoteSettings(),
    // PC control may start after this does: asked for when it is needed.
    power: () => host.find<ComputerPower>(),
    channel: host.find<DeviceChannel>(),
    pagesAddress: () => host.pagesAddress,
  );
  noteTaker = taker;
  host.provide<NoteTaker>(taker);
  unawaited(() async {
    taker.settings = await store.loadSettings();
    await taker.load();
  }());
  host.hear(NoteVoice(taker).hear);
  host.addSettings(
    AddonSettings(
      tab: SettingsTab.system,
      title: () => tr('noteTaker.name', 'Note taker'),
      build: (context) => NoteSettingsSection(taker: taker),
    ),
  );
  host.addPages(NotePages(taker).answer);
}
