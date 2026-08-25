import 'package:flutter/material.dart';

import '../models/network.dart';
import '../theme/app_theme.dart';

/// Health → colour, in one place so the cards and the wiring never disagree.
///
/// Reuses the app's semantic palette rather than inventing greens; [StatusColors]
/// already has a light and dark variant of each.
Color nodeHealthColor(BuildContext context, NodeHealth health) {
  switch (health) {
    case NodeHealth.online:
      return StatusColors.ok(context);
    case NodeHealth.degraded:
      return StatusColors.failed(context);
    case NodeHealth.disabled:
      return StatusColors.warning(context);
    case NodeHealth.unknown:
      return Theme.of(context).colorScheme.onSurface.withOpacity(0.35);
  }
}

/// A stable colour per node name.
///
/// Same trick as BotAvatar's initial-letter fallback: derived from the name, so
/// a node keeps its identity colour across refreshes and between screens.
Color nodeIdentityColor(BuildContext context, String name) {
  final hue = (name.hashCode.abs() % 360).toDouble();
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return HSLColor.fromAHSL(1, hue, 0.45, isDark ? 0.42 : 0.72).toColor();
}

/// One compute node on the graph.
class NetworkNodeCard extends StatelessWidget {
  const NetworkNodeCard({
    super.key,
    required this.node,
    required this.onTap,
  });

  final NetworkNode node;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final health = nodeHealthColor(context, node.health);
    final identity = nodeIdentityColor(context, node.name);

    return Material(
      color: AppTheme.panel(context),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: health.withOpacity(0.55), width: 1.2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: identity,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      '${node.locality.group} · ${node.kind.label}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface.withOpacity(0.6),
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                node.name,
                style: theme.textTheme.bodySmall
                    ?.copyWith(fontWeight: FontWeight.w600),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const Spacer(),
              Text(
                _counts(),
                style: theme.textTheme.labelSmall,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Icon(
                    node.health == NodeHealth.online
                        ? Icons.circle
                        : Icons.circle_outlined,
                    size: 7,
                    color: health,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      node.health.label,
                      style: theme.textTheme.labelSmall?.copyWith(color: health),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _counts() {
    final parts = <String>[];
    if (node.botCount > 0) parts.add('${node.botCount} bots');
    if (node.modelCount > 0) parts.add('${node.modelCount} models');
    return parts.isEmpty ? 'no models' : parts.join(' · ');
  }
}

/// Tier zero: this phone.
///
/// Everything on this card is something the phone can itself observe. Nothing
/// here describes a node — see the must-not-claim list in network_state.dart.
class EdgeCard extends StatelessWidget {
  const EdgeCard({super.key, required this.edge});

  final EdgeInfo edge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rtt = edge.gatewayRttMs;
    return _Slab(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.smartphone, size: 15),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'This phone',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            [
              rtt == null ? 'gateway unreachable' : '${rtt}ms to gateway',
              if (edge.deviceAsrAvailable) 'speech on-device',
            ].join(' · '),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurface.withOpacity(0.6),
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

/// The single origin everything is reached through.
class GatewayCard extends StatelessWidget {
  const GatewayCard({
    super.key,
    required this.name,
    required this.url,
    required this.unassignedBots,
  });

  final String name;
  final String url;
  final int unassignedBots;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _Slab(
      accent: theme.colorScheme.primary,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.hub, size: 15, color: theme.colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  name,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            url,
            style: theme.textTheme.labelSmall?.copyWith(
              fontFamily: 'monospace',
              color: theme.colorScheme.onSurface.withOpacity(0.7),
            ),
            overflow: TextOverflow.ellipsis,
          ),
          if (unassignedBots > 0)
            Text(
              '$unassignedBots bots on the default backend',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurface.withOpacity(0.55),
              ),
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
  }
}

class _Slab extends StatelessWidget {
  const _Slab({required this.child, this.accent});

  final Widget child;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final border = accent ??
        Theme.of(context).colorScheme.onSurface.withOpacity(0.12);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.panel(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border.withOpacity(0.5)),
      ),
      child: child,
    );
  }
}
