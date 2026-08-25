import 'package:flutter/material.dart';

import '../models/models.dart';
import '../theme/app_theme.dart';

/// The message input row.
///
/// The trailing button is Send normally and Stop while a reply is streaming —
/// one control, because they are never both meaningful at once.
class ComposerBar extends StatelessWidget {
  const ComposerBar({
    super.key,
    required this.controller,
    required this.onSend,
    required this.onStop,
    required this.generating,
    this.enabled = true,
    this.micButton,
    this.hintText = 'Message',
    this.attachments = const [],
    this.onAttach,
    this.onRemoveAttachment,
  });

  final TextEditingController controller;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;
  final bool generating;
  final bool enabled;

  /// Push-to-talk control, omitted entirely when the server has no voice
  /// backend configured.
  final Widget? micButton;

  final String hintText;

  /// Staged images, shown above the input until the turn is sent.
  final List<OutgoingAttachment> attachments;

  /// Omitted when the bot's model cannot accept images, or when image
  /// attachment is compiled out.
  final VoidCallback? onAttach;
  final ValueChanged<int>? onRemoveAttachment;

  void _submit() {
    final text = controller.text.trim();
    // A photo with no caption is a valid turn: "what is this" is implied by
    // the bot's own system prompt, which is the whole point of an extractor.
    if (text.isEmpty && attachments.isEmpty) return;
    controller.clear();
    onSend(text);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        border: Border(
          top: BorderSide(
            color: theme.colorScheme.onSurface.withOpacity(0.08),
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (attachments.isNotEmpty)
              _AttachmentStrip(
                attachments: attachments,
                onRemove: onRemoveAttachment,
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (micButton != null) ...[
                  micButton!,
                  const SizedBox(width: 6),
                ],
                if (onAttach != null) ...[
                  _AttachButton(enabled: enabled, onTap: onAttach!),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: TextField(
                    controller: controller,
                    enabled: enabled,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.newline,
                    keyboardType: TextInputType.multiline,
                    decoration: InputDecoration(
                      hintText: hintText,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _ActionButton(
                  generating: generating,
                  enabled: enabled,
                  onSend: _submit,
                  onStop: onStop,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Thumbnails of what is about to be sent.
///
/// Staged rather than sent immediately so a photo can carry a caption, and so
/// a misfired shot can be dropped before it costs an upload.
class _AttachmentStrip extends StatelessWidget {
  const _AttachmentStrip({required this.attachments, this.onRemove});

  final List<OutgoingAttachment> attachments;
  final ValueChanged<int>? onRemove;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 78,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(bottom: 8, left: 2, right: 2),
        itemCount: attachments.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final attachment = attachments[i];
          return Stack(
            clipBehavior: Clip.none,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.memory(
                  attachment.bytes,
                  width: 70,
                  height: 70,
                  fit: BoxFit.cover,
                  // Decode at thumbnail size. Without this the full bitmap is
                  // held in memory for a 70px box.
                  cacheWidth: 210,
                ),
              ),
              if (onRemove != null)
                Positioned(
                  top: -6,
                  right: -6,
                  child: Material(
                    color: Theme.of(context).colorScheme.surface,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => onRemove!(i),
                      child: const Padding(
                        padding: EdgeInsets.all(3),
                        child: Icon(Icons.close, size: 15),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _AttachButton extends StatelessWidget {
  const _AttachButton({required this.enabled, required this.onTap});

  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: AppTheme.panel(context),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Icon(
            Icons.add_a_photo_outlined,
            size: 21,
            color: enabled
                ? scheme.onSurface.withOpacity(0.75)
                : scheme.onSurface.withOpacity(0.3),
          ),
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.generating,
    required this.enabled,
    required this.onSend,
    required this.onStop,
  });

  final bool generating;
  final bool enabled;
  final VoidCallback onSend;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (generating) {
      return Material(
        color: scheme.error,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onStop,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Icon(Icons.stop, color: scheme.onError, size: 22),
          ),
        ),
      );
    }

    return Material(
      color: enabled ? scheme.primary : AppTheme.panel(context),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: enabled ? onSend : null,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Icon(
            Icons.arrow_upward,
            size: 22,
            color:
                enabled ? scheme.onPrimary : scheme.onSurface.withOpacity(0.35),
          ),
        ),
      ),
    );
  }
}

/// Inline notice above the composer — used for the 409 conflict and for
/// recoverable stream errors.
class ComposerBanner extends StatelessWidget {
  const ComposerBanner({
    super.key,
    required this.message,
    required this.onDismiss,
    this.action,
    this.isError = false,
  });

  final String message;
  final VoidCallback onDismiss;
  final Widget? action;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = isError ? theme.colorScheme.error : theme.colorScheme.primary;

    return Container(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isError ? Icons.error_outline : Icons.info_outline,
            size: 18,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message, style: theme.textTheme.bodySmall),
                if (action != null) ...[
                  const SizedBox(height: 4),
                  action!,
                ],
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            onPressed: onDismiss,
            tooltip: 'Dismiss',
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}
