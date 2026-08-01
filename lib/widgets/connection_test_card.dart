import 'package:flutter/material.dart';

import '../state/settings_state.dart';
import '../theme/app_theme.dart';

/// Renders the result of Settings → Test connection as a checklist.
///
/// A checklist rather than a single verdict, because "it works" and "it
/// doesn't" are both too coarse here: a server can be perfectly reachable
/// while authentication is silently degraded (grace mode) or voice is simply
/// not configured. Those need different reactions, so they get different rows.
class ConnectionTestCard extends StatelessWidget {
  const ConnectionTestCard({super.key, required this.report});

  final ConnectionReport report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.panel(context),
        borderRadius: BorderRadius.circular(14),
      ),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final check in report.checks)
            Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    _iconFor(check.status),
                    size: 20,
                    color: _colorFor(context, check.status),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          check.label,
                          style: theme.textTheme.bodyMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          check.detail,
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static IconData _iconFor(CheckStatus status) {
    switch (status) {
      case CheckStatus.ok:
        return Icons.check_circle;
      case CheckStatus.warning:
        return Icons.warning_amber_rounded;
      case CheckStatus.failed:
        return Icons.error_outline;
      case CheckStatus.info:
        return Icons.info_outline;
    }
  }

  static Color _colorFor(BuildContext context, CheckStatus status) {
    switch (status) {
      case CheckStatus.ok:
        return StatusColors.ok(context);
      case CheckStatus.warning:
        return StatusColors.warning(context);
      case CheckStatus.failed:
        return StatusColors.failed(context);
      case CheckStatus.info:
        return StatusColors.info(context);
    }
  }
}
