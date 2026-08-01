import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/call_state.dart';
import '../theme/app_theme.dart';
import '../widgets/bot_avatar.dart';
import '../widgets/status_pill.dart';

/// A live call with a bot.
///
/// Pops with `true` when anything was said, so the chat screen knows to refetch
/// — relay-mode call turns are persisted server-side (app.py:5205-5213) and
/// belong in the conversation history.
class CallScreen extends StatefulWidget {
  const CallScreen({super.key, required this.bot});

  final Bot bot;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  late final CallState _call;
  final ScrollController _scroll = ScrollController();

  /// Auto-scroll is suppressed while the user is reading back through the call
  /// so far — yanking them to the bottom on every ASR partial would make it
  /// impossible to read anything but the newest line.
  bool _stickToBottom = true;

  @override
  void initState() {
    super.initState();
    _call = CallState(
      bot: widget.bot,
      api: appState.api,
      config: appState.settings.config,
    );
    // The ListenableBuilder below already handles rebuilds; this listener exists
    // only to follow the transcript as ASR and reply lines land.
    _call.addListener(_onCallChanged);
    _scroll.addListener(_onScroll);
    _call.dial();
  }

  @override
  void dispose() {
    _call.removeListener(_onCallChanged);
    _scroll.removeListener(_onScroll);
    // Disposing tears down the peer connection, the microphone and the event
    // stream. Nothing else in the app holds a reference to them.
    _call.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    // 80px of slack so a small drag doesn't disable follow-along.
    _stickToBottom = position.pixels >= position.maxScrollExtent - 80;
  }

  void _onCallChanged() {
    if (_stickToBottom) _scrollToBottom();
  }

  void _scrollToBottom() {
    // Post-frame: the new line isn't laid out yet when the notification fires,
    // so maxScrollExtent is still the old value at this point.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Future<void> _hangUp() async {
    await _call.hangUp();
    if (!mounted) return;
    Navigator.of(context).pop(_call.didExchangeTurns);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return PopScope(
      // Leaving without hanging up would strand the microphone and the peer
      // connection, so the back gesture routes through the same teardown.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _hangUp();
      },
      child: Scaffold(
        body: SafeArea(
          child: ListenableBuilder(
            listenable: _call,
            builder: (context, _) {
              return Column(
                children: [
                  const SizedBox(height: 28),
                  BotAvatar(
                    title: widget.bot.title,
                    bytes: widget.bot.avatarBytes,
                    size: 96,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    widget.bot.title,
                    style: theme.textTheme.headlineSmall,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 14),
                  StatusPill(
                    label: _call.statusText,
                    busy: _call.phase == CallPhase.connecting ||
                        _call.phase == CallPhase.thinking ||
                        _call.phase == CallPhase.transcribing,
                    icon: _iconFor(_call.phase),
                  ),
                  if (_call.failureHint != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                      child: _Notice(
                        message: _call.failureHint!,
                        color: theme.colorScheme.error,
                        // The raw ICE/peer-connection states. A failed call is
                        // otherwise unreportable — this is the difference
                        // between "it didn't work" and a fixable diagnosis.
                        detail: _call.diagnostics,
                      ),
                    ),
                  if (_call.error != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                      child: _Notice(
                        message: _call.error!,
                        color: theme.colorScheme.error,
                      ),
                    ),
                  const SizedBox(height: 20),
                  Expanded(child: _transcript()),
                  _controls(),
                  const SizedBox(height: 20),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  static IconData? _iconFor(CallPhase phase) {
    switch (phase) {
      case CallPhase.listening:
        return Icons.mic;
      case CallPhase.speaking:
        return Icons.volume_up;
      case CallPhase.ended:
        return Icons.call_end;
      default:
        return null;
    }
  }

  Widget _transcript() {
    final theme = Theme.of(context);
    if (_call.transcript.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: Text(
            _call.phase == CallPhase.connecting
                ? 'Setting up the call…'
                : 'Say something — the bot is listening.',
            style: theme.textTheme.bodyMedium,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      itemCount: _call.transcript.length,
      itemBuilder: (context, i) {
        final line = _call.transcript[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: line.isUser
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              Text(
                line.isUser ? 'You' : widget.bot.title,
                style: theme.textTheme.labelSmall,
              ),
              const SizedBox(height: 2),
              Text(
                line.text,
                style: theme.textTheme.bodyMedium,
                textAlign: line.isUser ? TextAlign.right : TextAlign.left,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _controls() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _CircleButton(
          icon: _call.muted ? Icons.mic_off : Icons.mic,
          label: _call.muted ? 'Unmute' : 'Mute',
          onTap: _call.toggleMute,
          active: _call.muted,
        ),
        _CircleButton(
          icon: Icons.call_end,
          label: 'End',
          onTap: _hangUp,
          background: Theme.of(context).colorScheme.error,
          foreground: Theme.of(context).colorScheme.onError,
          size: 64,
        ),
        _CircleButton(
          icon: _call.speakerOn ? Icons.volume_up : Icons.hearing,
          label: _call.speakerOn ? 'Speaker' : 'Earpiece',
          onTap: _call.toggleSpeaker,
          active: _call.speakerOn,
        ),
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.message, required this.color, this.detail});

  final String message;
  final Color color;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Column(
        children: [
          Text(
            message,
            style: theme.textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
          if (detail != null && detail!.isNotEmpty) ...[
            const SizedBox(height: 8),
            SelectableText(
              detail!,
              style: theme.textTheme.labelSmall?.copyWith(
                fontFamily: 'monospace',
                color: theme.colorScheme.onSurface.withOpacity(0.7),
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.background,
    this.foreground,
    this.size = 56,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;
  final Color? background;
  final Color? foreground;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bg = background ??
        (active
            ? theme.colorScheme.primary.withOpacity(0.25)
            : AppTheme.panel(context));
    final fg = foreground ?? theme.colorScheme.onSurface;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: bg,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon, color: fg, size: size * 0.42),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(label, style: theme.textTheme.labelSmall),
      ],
    );
  }
}
