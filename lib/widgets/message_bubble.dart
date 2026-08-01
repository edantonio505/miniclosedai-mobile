import 'package:flutter/material.dart';

import '../models/models.dart';
import '../theme/app_theme.dart';

/// One turn in the conversation.
///
/// Assistant replies are rendered as plain selectable text rather than
/// markdown. The server sends markdown and the web UI renders it, but a
/// markdown dependency is out of scope for v1 — plain text is honest about
/// what it is, whereas half-rendered markdown is worse than none.
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    this.isPending = false,
  });

  /// A locally-created turn the server has not confirmed yet. Dimmed.
  final bool isPending;
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isUser = message.isUser;
    final scheme = theme.colorScheme;

    final bubble = Container(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.of(context).size.width * 0.82,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: isUser
            ? scheme.primary.withOpacity(theme.brightness == Brightness.dark
                ? 0.28
                : 0.16)
            : AppTheme.panel(context),
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(isUser ? 16 : 4),
          bottomRight: Radius.circular(isUser ? 4 : 16),
        ),
      ),
      child: Column(
        crossAxisAlignment:
            isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (message.attachments.isNotEmpty || message.imagePartCount > 0)
            _Attachments(message: message),
          if (message.displayText.isNotEmpty)
            SelectableText(
              message.displayText,
              style: theme.textTheme.bodyMedium,
            ),
          if (message.edited)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'edited',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurface.withOpacity(0.5),
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
        ],
      ),
    );

    return Opacity(
      opacity: isPending ? 0.55 : 1,
      child: Align(
        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: bubble,
      ),
    );
  }
}

/// Attachment chips. Images are counted rather than rendered — the inline
/// base64 in `content` is the user's original upload and can be very large.
class _Attachments extends StatelessWidget {
  const _Attachments({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final chips = <Widget>[];

    for (final a in message.attachments) {
      final detail = <String>[
        if (a.pageCount != null) '${a.pageCount}p',
        if (a.truncated) 'truncated',
      ].join(' · ');
      chips.add(_Chip(
        icon: _iconFor(a.kind),
        label: detail.isEmpty ? a.name : '${a.name} ($detail)',
      ));
    }

    // Only surface a raw image count when there was no attachment metadata to
    // describe them, otherwise the same file gets two chips.
    if (message.attachments.isEmpty && message.imagePartCount > 0) {
      chips.add(_Chip(
        icon: Icons.image_outlined,
        label: '${message.imagePartCount} image'
            '${message.imagePartCount == 1 ? '' : 's'}',
      ));
    }

    if (chips.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: EdgeInsets.only(
          bottom: message.displayText.isEmpty ? 0 : 8),
      child: Wrap(spacing: 6, runSpacing: 6, children: chips),
    );
  }

  static IconData _iconFor(String? kind) {
    switch (kind) {
      case 'image':
        return Icons.image_outlined;
      case 'pdf':
        return Icons.picture_as_pdf_outlined;
      case 'text':
        return Icons.description_outlined;
      default:
        return Icons.attach_file;
    }
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.onSurface.withOpacity(0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall,
            ),
          ),
        ],
      ),
    );
  }
}

/// The assistant bubble while a reply is streaming.
///
/// Reasoning tokens get a collapsible panel above the text. Note that thinking
/// is **never persisted** by the server — it exists only on the wire — so this
/// panel disappears when the turn finishes and the conversation is refetched.
/// That is correct behaviour, not a bug.
class StreamingBubble extends StatelessWidget {
  const StreamingBubble({
    super.key,
    required this.text,
    required this.thinking,
    this.thinkingTruncated = false,
  });

  final String text;
  final String thinking;
  final bool thinkingTruncated;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.82,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.panel(context),
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(4),
            bottomRight: Radius.circular(16),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (thinking.isNotEmpty)
              Theme(
                // ExpansionTile draws its own dividers; suppress them so the
                // panel reads as part of the bubble.
                data: theme.copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 8),
                  initiallyExpanded: text.isEmpty,
                  title: Text(
                    thinkingTruncated ? 'Thinking (truncated)' : 'Thinking',
                    style: theme.textTheme.labelMedium,
                  ),
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        thinking,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontStyle: FontStyle.italic,
                          color:
                              theme.colorScheme.onSurface.withOpacity(0.7),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (text.isEmpty && thinking.isEmpty)
              const _TypingIndicator()
            else if (text.isNotEmpty)
              Text(text, style: theme.textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }
}

/// Shown between "request sent" and the first token, which on a cold model can
/// be several seconds.
class _TypingIndicator extends StatelessWidget {
  const _TypingIndicator();

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: Theme.of(context).colorScheme.onSurface.withOpacity(0.5),
          ),
        ),
        const SizedBox(width: 10),
        Text('Thinking…', style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}
