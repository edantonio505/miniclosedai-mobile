import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// The phase indicator shared by push-to-talk and live calls.
///
/// Voice turns have real dead time — ASR, then a possibly cold model, then TTS
/// — and the server narrates it with `status` frames. Showing that narration is
/// the difference between "it's working" and "it's frozen".
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.label,
    this.busy = true,
    this.icon,
  });

  final String label;
  final bool busy;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    if (label.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.panel(context),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            SizedBox(
              width: 13,
              height: 13,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: theme.colorScheme.primary,
              ),
            )
          else if (icon != null)
            Icon(icon, size: 15, color: theme.colorScheme.primary),
          if (busy || icon != null) const SizedBox(width: 9),
          Text(label, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}
