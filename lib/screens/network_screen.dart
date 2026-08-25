import 'package:flutter/material.dart';

import '../models/network.dart';
import '../state/app_state.dart';
import '../state/network_state.dart';
import '../widgets/error_view.dart';
import '../widgets/network_graph.dart';
import '../widgets/network_node_card.dart';
import 'node_detail_screen.dart';

/// The compute mesh behind the server.
///
/// Bots are configured in the web UI and the list screen shows them flat, so
/// from the phone every bot looks like it comes from the same place. It does
/// not: `GET /api/backends` describes a real mesh of nodes on the gateway's
/// host, its LAN, and the public internet, some of which proxy onward again.
///
/// Read-only. Nothing on this screen writes, with the single exception of the
/// opt-in probe on the node detail screen, which says so before it runs.
class NetworkScreen extends StatefulWidget {
  const NetworkScreen({super.key});

  @override
  State<NetworkScreen> createState() => _NetworkScreenState();
}

class _NetworkScreenState extends State<NetworkScreen>
    with SingleTickerProviderStateMixin {
  late final NetworkState _net;

  /// Drives the packets. Created here but NOT started — same rule as
  /// MicButton's halo: a permanently repeating controller would rebuild the
  /// canvas forever for nothing.
  late final AnimationController _packet;

  int _lastFlightSeq = 0;

  @override
  void initState() {
    super.initState();
    _net = NetworkState(api: appState.api, bots: appState.bots);
    _packet = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    _net.addListener(_onNetworkChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _net.refresh());
  }

  @override
  void dispose() {
    _net.removeListener(_onNetworkChanged);
    _packet.dispose();
    _net.dispose();
    super.dispose();
  }

  /// Starts and stops the animation on a transition rather than on every
  /// rebuild — the ListenableBuilder below already handles redrawing.
  void _onNetworkChanged() {
    if (_net.flightSeq != _lastFlightSeq) {
      _lastFlightSeq = _net.flightSeq;
      if (_net.flightActive && !_packet.isAnimating) _packet.repeat();
    }
    if (!_net.flightActive && _packet.isAnimating) {
      _packet.stop();
      _packet.value = 0;
    }
  }

  Future<void> _trace() => _net.refresh(trace: true);

  Future<void> _openNode(NetworkNode node) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NodeDetailScreen(node: node, state: _net),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _net,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(
            title: const Text('Network'),
            actions: [
              IconButton(
                icon: const Icon(Icons.route_outlined),
                tooltip: 'Trace',
                onPressed: _net.loading ? null : _trace,
              ),
            ],
          ),
          body: SafeArea(child: _body()),
        );
      },
    );
  }

  Widget _body() {
    final topology = _net.topology;

    if (_net.error != null && topology == null) {
      return ErrorView(
        message: _net.error!,
        onRetry: () => _net.refresh(),
      );
    }
    if (topology == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return RefreshIndicator(
      onRefresh: () => _net.refresh(),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          _caption(),
          if (_net.warning != null) _warning(_net.warning!),
          LayoutBuilder(
            builder: (context, constraints) {
              final layout =
                  NetworkLayout.compute(topology, Size(constraints.maxWidth, 0));
              return SizedBox(
                width: layout.canvasSize.width,
                height: layout.canvasSize.height,
                child: _graph(topology, layout),
              );
            },
          ),
          _footer(),
        ],
      ),
    );
  }

  Widget _graph(NetworkTopology topology, NetworkLayout layout) {
    final theme = Theme.of(context);
    final legColors = <int, Color>{
      for (final node in topology.nodes)
        node.id: nodeHealthColor(context, node.health),
    };
    final dashed = <int>{
      for (final node in topology.nodes)
        if (node.health == NodeHealth.disabled ||
            node.health == NodeHealth.unknown)
          node.id,
    };
    final packetPaths = <List<Offset>>[
      for (final id in _net.flightNodeIds) layout.flightPath(id),
    ]..removeWhere((p) => p.length < 2);

    return Stack(
      children: [
        // Only this rebuilds per frame; the node widgets below are siblings,
        // so a running packet does not rebuild six cards sixty times a second.
        AnimatedBuilder(
          animation: _packet,
          builder: (context, _) => CustomPaint(
            size: layout.canvasSize,
            painter: NetworkPainter(
              layout: layout,
              legColors: legColors,
              dashedLegs: dashed,
              spineColor: theme.colorScheme.onSurface.withOpacity(0.22),
              packetColor: theme.colorScheme.primary,
              packetPaths: _net.flightActive ? packetPaths : const [],
              packetT: _packet.value,
              revision: topology.fetchedAt.millisecondsSinceEpoch,
            ),
          ),
        ),
        Positioned.fromRect(
          rect: layout.edgeRect,
          child: EdgeCard(edge: topology.edge),
        ),
        Positioned.fromRect(
          rect: layout.gatewayRect,
          child: GatewayCard(
            name: topology.instanceName ?? 'MiniClosedAI',
            url: topology.edge.gatewayUrl,
            unassignedBots: topology.unassignedBotCount,
          ),
        ),
        for (final node in topology.nodes)
          if (layout.nodeRects[node.id] != null)
            Positioned.fromRect(
              rect: layout.nodeRects[node.id]!,
              child: NetworkNodeCard(node: node, onTap: () => _openNode(node)),
            ),
      ],
    );
  }

  Widget _caption() {
    final theme = Theme.of(context);
    final topology = _net.topology;
    final ms = _net.refreshMs;
    final text = _net.loading
        ? 'Tracing…'
        : topology == null
            ? ''
            : '${topology.nodes.length} nodes · '
                '${topology.onlineCount} up · '
                '${topology.modelCount} models'
                '${ms == null ? '' : ' · refreshed in ${ms}ms'}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        children: [
          if (_net.loading)
            const SizedBox(
              width: 13,
              height: 13,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          if (_net.loading) const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: theme.textTheme.bodySmall),
          ),
        ],
      ),
    );
  }

  Widget _warning(String message) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.error;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withOpacity(0.35)),
        ),
        child: Text(message, style: theme.textTheme.bodySmall),
      ),
    );
  }

  /// The honesty line. This screen shows a lot of infrastructure the phone
  /// never touched, and saying so is cheaper than being asked.
  Widget _footer() {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      child: Text(
        'node health reported by the gateway  ·  phone measures gateway RTT only',
        textAlign: TextAlign.center,
        style: theme.textTheme.labelSmall?.copyWith(
          fontFamily: 'monospace',
          color: theme.colorScheme.onSurface.withOpacity(0.7),
        ),
      ),
    );
  }
}
