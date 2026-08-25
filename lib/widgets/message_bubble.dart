import 'package:flutter/material.dart';

import '../models/models.dart';
import '../theme/app_theme.dart';
import 'markdown_text.dart';

/// One turn in the conversation.
///
/// Assistant replies are rendered as Markdown; the user's own turns are not.
///
/// That asymmetry is deliberate. The server sends Markdown and the model means
/// it, so a reply full of raw `**` is just broken. What the *user* typed is
/// theirs — silently eating their asterisks, or turning `2 * 3 * 4` into
/// italics, would be the app editing their words back at them.
///
/// The original objection to Markdown here — that half-rendered Markdown is
/// worse than none — still stands, and is answered in the parser rather than
/// avoided: see the tolerance rule in models/markdown.dart.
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
          if (message.imageBytes.isNotEmpty)
            _InlineImages(message: message, alignEnd: isUser),
          if (message.attachments.isNotEmpty || message.imagePartCount > 0)
            _Attachments(message: message),
          if (message.displayText.isNotEmpty)
            isUser
                ? SelectableText(
                    message.displayText,
                    style: theme.textTheme.bodyMedium,
                  )
                : MarkdownText(
                    text: message.displayText,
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

/// The images a turn carries, as thumbnails.
///
/// Only the ones ChatMessage was willing to decode appear here — anything over
/// its size or count cap is left to the chip below, so a huge browser upload
/// still shows up, just not as pixels. Decoding happens at `cacheWidth`, which
/// bounds the bitmap regardless of the source resolution: a 1600px JPEG
/// decoded at full size would hold ~10 MB as a bitmap for a 150px box.
class _InlineImages extends StatelessWidget {
  const _InlineImages({required this.message, required this.alignEnd});

  final ChatMessage message;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start,
        children: [
          for (final bytes in message.imageBytes)
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.memory(
                bytes,
                width: 150,
                fit: BoxFit.cover,
                cacheWidth: 450,
                // A turn that round-tripped through the server can carry an
                // image this device cannot decode (HEIC from another phone).
                // The chip below still names it.
                errorBuilder: (context, _, __) => const SizedBox.shrink(),
              ),
            ),
        ],
      ),
    );
  }
}

/// Attachment chips. Images that were too large to decode are counted here
/// rather than rendered.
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
    // describe them, otherwise the same file gets two chips. Images already
    // rendered as thumbnails are subtracted, so the chip counts exactly what
    // is NOT visible rather than restating the whole turn.
    final undrawn = message.imagePartCount - message.imageBytes.length;
    if (message.attachments.isEmpty && undrawn > 0) {
      chips.add(_Chip(
        icon: Icons.image_outlined,
        label: '$undrawn more image${undrawn == 1 ? '' : 's'}',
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
              // Rendered live rather than after the fact: the parser leaves
              // an unterminated `**` as literal text, so a half-arrived
              // construct shows what the model actually sent instead of
              // flickering the rest of the reply into bold.
              MarkdownText(text: text, style: theme.textTheme.bodyMedium),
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
