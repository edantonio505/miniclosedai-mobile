import 'package:flutter/material.dart';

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

  void _submit() {
    final text = controller.text.trim();
    if (text.isEmpty) return;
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
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (micButton != null) ...[
              micButton!,
              const SizedBox(width: 6),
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
            color: enabled
                ? scheme.onPrimary
                : scheme.onSurface.withOpacity(0.35),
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
