import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../models/models.dart';
import '../data/image_capture.dart';
import '../state/app_state.dart';
import '../state/chat_state.dart';
import '../state/voice_turn_state.dart';
import '../widgets/bot_avatar.dart';
import '../widgets/composer_bar.dart';
import '../widgets/error_view.dart';
import '../widgets/message_bubble.dart';
import '../widgets/mic_button.dart';
import '../widgets/status_pill.dart';
import 'call_screen.dart';
import 'settings_screen.dart';

/// A conversation with one bot: text chat plus push-to-talk, with a call
/// button in the app bar.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.bot});

  final Bot bot;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  late final ChatState _chat;
  late final VoiceTurnState _voice;
  final TextEditingController _composer = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final ImageCapture _capture = ImageCapture();

  /// Auto-scroll is suppressed while the user is reading back through history —
  /// yanking them to the bottom on every token makes a streaming reply
  /// impossible to read around.
  bool _stickToBottom = true;

  @override
  void initState() {
    super.initState();
    _chat = ChatState(bot: widget.bot, api: appState.api);
    _voice = VoiceTurnState(chat: _chat, api: appState.api);
    _chat.addListener(_onStateChanged);
    _voice.addListener(_onStateChanged);
    _scroll.addListener(_onScroll);
    _chat.open();
  }

  @override
  void dispose() {
    _chat.removeListener(_onStateChanged);
    _voice.removeListener(_onStateChanged);
    _scroll.removeListener(_onScroll);
    // Order matters: the voice turn holds a recorder and an audio sink that
    // reference the chat state.
    _voice.dispose();
    _chat.dispose();
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    // 80px of slack so a small drag doesn't disable follow-along.
    _stickToBottom = position.pixels >= position.maxScrollExtent - 80;
  }

  void _onStateChanged() {
    // A refused send hands the text back rather than losing it.
    final restored = _chat.restoredText;
    if (restored != null) {
      _composer.text = restored;
      // The photo comes back too — otherwise a 409 would mean walking back to
      // the document and shooting it again.
      final images = _chat.restoredAttachments;
      if (images.isNotEmpty) {
        setState(() => _attachments = List.of(images));
      }
      _chat.consumeRestoredText();
    }
    if (_stickToBottom) _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  /// Staged images, held here rather than in ChatState because they belong to
  /// the composer: they exist only until the turn is sent, and a screen that
  /// never sends one should leave no trace in the conversation's state.
  List<OutgoingAttachment> _attachments = const [];

  bool get _canAttach =>
      kUseImageAttachments && appState.bots.mayAcceptImages(widget.bot.model);

  Future<void> _pickImage() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take a photo'),
              onTap: () => Navigator.of(context).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from library'),
              onTap: () => Navigator.of(context).pop(ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    final result = await _capture.pick(source);
    if (!mounted) return;
    if (result.isCancelled) return;
    if (result.error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(result.error!)));
      return;
    }
    setState(() => _attachments = [..._attachments, result.attachment!]);
  }

  void _removeAttachment(int index) {
    if (index < 0 || index >= _attachments.length) return;
    setState(() {
      final next = List.of(_attachments)..removeAt(index);
      _attachments = next;
    });
  }

  /// Push-to-talk, carrying whatever is staged in the composer.
  ///
  /// The attachments are cleared only if the turn reported that it used them —
  /// a tap instead of a hold, or a recognizer that heard nothing, must leave
  /// the photo exactly where it was rather than making the user shoot it again.
  Future<void> _sendVoice() async {
    final staged = _attachments;
    final used = await _voice.stopAndSend(attachments: staged);
    if (!mounted || !used) return;
    setState(() => _attachments = const []);
  }

  Future<void> _send(String text) async {
    final outgoing = _attachments;
    // Cleared before the await so a slow upload cannot be double-sent by an
    // impatient second tap.
    setState(() => _attachments = const []);
    await _chat.send(text, attachments: outgoing);
  }

  Future<void> _openCall() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => CallScreen(bot: widget.bot)),
    );
    if (!mounted) return;
    // Call turns are persisted server-side, so pull them into the transcript.
    if (changed == true) await _chat.refetch();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final voiceAvailable = appState.bots.voiceAvailable;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            BotAvatar(
              title: widget.bot.title,
              bytes: widget.bot.avatarBytes,
              size: 30,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.bot.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (widget.bot.model != null)
                    Text(
                      widget.bot.model!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (voiceAvailable)
            IconButton(
              icon: const Icon(Icons.call),
              tooltip: 'Call this bot',
              onPressed: _openCall,
            ),
          PopupMenuButton<String>(
            onSelected: (value) {
              switch (value) {
                case 'refresh':
                  _chat.refetch();
                  break;
                case 'settings':
                  _openSettings();
                  break;
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'refresh', child: Text('Refresh')),
              PopupMenuItem(value: 'settings', child: Text('Settings')),
            ],
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([_chat, _voice]),
        builder: (context, _) {
          return Column(
            children: [
              Expanded(child: _transcript()),
              // While recording, the elapsed timer and the cancel hint matter
              // more than a phase label; afterwards the phase label is all
              // there is to show.
              if (_voice.phase == VoicePhase.recording)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: RecordingIndicator(
                    elapsed: _voice.elapsed,
                    // Words appear as the device recognises them, which also
                    // tells the user at a glance whether on-device
                    // transcription is working on this handset.
                    partialTranscript: _voice.livePartial,
                  ),
                )
              // `isSpeaking` is checked as well as the phase because the reply
              // keeps playing after `{end}` returns the phase to idle — that
              // tail is exactly when a reply "goes on too long".
              else if (_voice.phase != VoicePhase.idle || _voice.isSpeaking)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      StatusPill(
                        label: _voice.phase == VoicePhase.idle
                            ? 'Speaking…'
                            : _voice.statusText,
                      ),
                      if (_voice.isSpeaking) ...[
                        const SizedBox(width: 8),
                        // Silences the speaker only. The reply is already
                        // persisted server-side, so nothing is lost.
                        IconButton(
                          onPressed: _voice.stopPlayback,
                          icon: const Icon(Icons.stop_circle_outlined),
                          iconSize: 22,
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints:
                              const BoxConstraints(minWidth: 34, minHeight: 34),
                          tooltip: 'Stop speaking',
                        ),
                      ],
                    ],
                  ),
                ),
              if (_voice.error != null)
                ComposerBanner(
                  message: _voice.error!,
                  isError: true,
                  onDismiss: _voice.clearError,
                ),
              if (_chat.conflictNotice != null)
                ComposerBanner(
                  message: _chat.conflictNotice!,
                  onDismiss: _chat.dismissConflictNotice,
                  action: TextButton(
                    onPressed: () async {
                      await _chat.cancel();
                      _chat.dismissConflictNotice();
                    },
                    child: const Text('Stop the other reply'),
                  ),
                ),
              if (_chat.error != null)
                ComposerBanner(
                  message: _chat.error!,
                  isError: true,
                  onDismiss: _chat.clearError,
                ),
              ComposerBar(
                controller: _composer,
                generating: _chat.generating,
                enabled: !_voice.isBusy,
                onSend: _send,
                onStop: _chat.cancel,
                attachments: _attachments,
                onAttach: _canAttach ? _pickImage : null,
                onRemoveAttachment: _removeAttachment,
                micButton: voiceAvailable
                    ? MicButton(
                        recording: _voice.phase == VoicePhase.recording,
                        enabled: !_chat.busy && !_voice.isBusy,
                        elapsed: _voice.elapsed,
                        onStart: _voice.startRecording,
                        onFinish: _sendVoice,
                        onCancel: _voice.cancelRecording,
                      )
                    : null,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _transcript() {
    if (_chat.loading && _chat.messages.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_chat.error != null && _chat.messages.isEmpty && !_chat.generating) {
      return ErrorView(
        message: _chat.error!,
        onRetry: _chat.open,
        onOpenSettings: _openSettings,
      );
    }

    final items = <Widget>[
      for (final message in _chat.messages) MessageBubble(message: message),
      if (_chat.pendingUserText != null)
        MessageBubble(
          message: ChatMessage.local(
            role: 'user',
            text: _chat.pendingUserText!,
            images: _chat.pendingImages,
          ),
          isPending: true,
        ),
      if (_chat.generating || _chat.hasStreamingContent)
        StreamingBubble(
          text: _chat.streamingText,
          thinking: _chat.thinkingText,
          thinkingTruncated: _chat.thinkingTruncated,
        ),
      // A voice turn streams the same way a typed one does, but through its
      // own request — mirror it into the transcript so the user watches the
      // exchange happen rather than staring at a status pill.
      if (_voice.transcript != null && _voice.transcript!.isNotEmpty)
        MessageBubble(
          message:
              ChatMessage.local(role: 'user', text: _voice.transcript!),
          isPending: true,
        ),
      if (_voice.isBusy && _voice.phase != VoicePhase.recording)
        StreamingBubble(text: _voice.replyText, thinking: ''),
    ];

    if (items.isEmpty) {
      return EmptyView(
        title: widget.bot.title,
        message: 'Say something to get started.',
        icon: Icons.chat_bubble_outline,
      );
    }

    return ListView.separated(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, i) => items[i],
    );
  }
}
