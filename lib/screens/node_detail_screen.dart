import 'package:flutter/material.dart';

import '../models/models.dart';
import '../models/network.dart';
import '../state/app_state.dart';
import '../state/network_state.dart';
import '../state/settings_state.dart';
import '../theme/app_theme.dart';
import '../widgets/bot_card.dart';
import '../widgets/connection_test_card.dart';
import '../widgets/network_node_card.dart';
import 'chat_screen.dart';

/// One compute node: its health, its catalog, and the bots served from it.
///
/// The bots section is the point of the screen — it is the difference between
/// "there is a node called interdata" and "these six conversations are
/// answered there".
class NodeDetailScreen extends StatefulWidget {
  const NodeDetailScreen({
    super.key,
    required this.node,
    required this.state,
  });

  final NetworkNode node;
  final NetworkState state;

  @override
  State<NodeDetailScreen> createState() => _NodeDetailScreenState();
}

class _NodeDetailScreenState extends State<NodeDetailScreen> {
  /// Re-reads from the state so a re-check is reflected here, falling back to
  /// the snapshot we were pushed with.
  NetworkNode get _node =>
      widget.state.topology?.nodeById(widget.node.id) ?? widget.node;

  List<Bot> get _bots =>
      appState.bots.bots.where((b) => b.backendId == _node.id).toList();

  Future<void> _probe() async {
    final bots = _bots;
    if (bots.isEmpty) return;
    final bot = bots.first;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Send a real request?'),
        content: Text(
          'This asks ${bot.title} for one short reply so the round trip can be '
          'timed, then cancels the generation.\n\n'
          'Unlike Trace, this runs a model on ${_node.name}. It is sent with '
          'history and persistence off, but point it at a scratch bot the '
          'first time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Send'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.state.probeNode(node: _node, bot: bot);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.state,
      builder: (context, _) {
        final node = _node;
        return Scaffold(
          appBar: AppBar(title: Text(node.name)),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              _header(node),
              const SizedBox(height: 16),
              ConnectionTestCard(report: _healthReport(node)),
              const SizedBox(height: 16),
              _actions(node),
              if (widget.state.probeError != null ||
                  widget.state.probeTtftMs != null) ...[
                const SizedBox(height: 12),
                _probeResult(),
              ],
              const SizedBox(height: 20),
              _botsSection(node),
              const SizedBox(height: 20),
              _modelsSection(node),
            ],
          ),
        );
      },
    );
  }

  Widget _header(NetworkNode node) {
    final theme = Theme.of(context);
    final health = nodeHealthColor(context, node.health);
    return Row(
      children: [
        Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: nodeIdentityColor(context, node.name),
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(node.name, style: theme.textTheme.titleMedium),
              const SizedBox(height: 2),
              Text(
                '${node.kind.label} · ${node.locality.label}',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
        Text(node.health.label,
            style: theme.textTheme.labelMedium?.copyWith(color: health)),
      ],
    );
  }

  /// Reuses the Settings checklist idiom rather than inventing a second one.
  ConnectionReport _healthReport(NetworkNode node) {
    final fetched = widget.state.topology?.fetchedAt;
    final at = fetched == null
        ? 'the last refresh'
        : '${fetched.hour.toString().padLeft(2, '0')}:'
            '${fetched.minute.toString().padLeft(2, '0')}';

    return ConnectionReport(
      reachable: node.health == NodeHealth.online,
      checks: [
        ConnectionCheck(
          label: 'Enabled',
          status: node.backend.enabled ? CheckStatus.ok : CheckStatus.warning,
          detail: node.backend.enabled
              ? 'Switched on in the Backends page.'
              : 'Switched off — the gateway will not route to it.',
        ),
        ConnectionCheck(
          label: 'Reachable from gateway',
          status: switch (node.health) {
            NodeHealth.online => CheckStatus.ok,
            NodeHealth.degraded => CheckStatus.failed,
            NodeHealth.disabled => CheckStatus.info,
            NodeHealth.unknown => CheckStatus.info,
          },
          // The wording matters: this is not something the phone found out.
          detail: switch (node.health) {
            NodeHealth.online =>
              'MiniClosedAI reached this backend as of $at. The phone does not '
                  'probe this address.',
            NodeHealth.degraded =>
              'MiniClosedAI could not reach this backend as of $at. The phone '
                  'does not probe this address, so this is the gateway\'s view, '
                  'not yours.',
            NodeHealth.disabled => 'Not checked — the backend is disabled.',
            NodeHealth.unknown => 'The gateway did not report a status.',
          },
        ),
        ConnectionCheck(
          label: 'API key',
          status: node.backend.apiKeySet ? CheckStatus.ok : CheckStatus.info,
          detail: node.backend.apiKeySet
              ? 'A key is stored on the server for this backend.'
              : 'No key stored — fine for a backend that does not need one.',
        ),
        ConnectionCheck(
          label: 'Address',
          status: CheckStatus.info,
          detail: '${node.backend.baseUrl}\n'
              'Written from the gateway\'s point of view.',
        ),
      ],
    );
  }

  Widget _actions(NetworkNode node) {
    final bots = _bots;
    final probing = widget.state.probing;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        OutlinedButton.icon(
          onPressed: probing ? null : () => widget.state.recheckNode(node.id),
          icon: const Icon(Icons.refresh, size: 17),
          label: const Text('Re-check'),
        ),
        Tooltip(
          message: bots.isEmpty
              ? 'No bots are configured on this node, so there is nothing to ask.'
              : 'Times a real round trip to this node',
          child: FilledButton.icon(
            onPressed: bots.isEmpty || probing ? null : _probe,
            icon: probing
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.bolt_outlined, size: 17),
            label: const Text('Send a real request'),
          ),
        ),
      ],
    );
  }

  Widget _probeResult() {
    final theme = Theme.of(context);
    final error = widget.state.probeError;
    final ttft = widget.state.probeTtftMs;
    final ok = error == null && ttft != null;
    final color = ok ? StatusColors.ok(context) : theme.colorScheme.error;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Text(
        ok ? 'First token in ${ttft}ms.' : (error ?? 'The request failed.'),
        style: theme.textTheme.bodySmall,
      ),
    );
  }

  Widget _botsSection(NetworkNode node) {
    final theme = Theme.of(context);
    final bots = _bots;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Bots served here', style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        if (bots.isEmpty)
          Text(
            node.kind == BackendKind.voice
                ? 'Voice backends serve speech, not conversations.'
                : 'No bots are configured on this node.',
            style: theme.textTheme.bodySmall,
          )
        else
          for (final bot in bots)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: BotCard(
                bot: bot,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => ChatScreen(bot: bot)),
                ),
              ),
            ),
      ],
    );
  }

  Widget _modelsSection(NetworkNode node) {
    final theme = Theme.of(context);
    if (node.models.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Models', style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          Text(
            node.health == NodeHealth.degraded
                ? 'No catalog — the gateway cannot reach this node.'
                : 'No models reported.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('Models', style: theme.textTheme.titleSmall),
            const Spacer(),
            Text(
              node.residentLabel,
              style: theme.textTheme.labelSmall,
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (final model in node.models)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.panel(context),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(model.name, style: theme.textTheme.bodyMedium),
                if (model.specLabel.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(model.specLabel, style: theme.textTheme.labelSmall),
                ],
                if (model.capabilities.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final cap in model.capabilities) _Chip(label: cap),
                    ],
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurface.withOpacity(0.55);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.4)),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(color: color),
      ),
    );
  }
}
