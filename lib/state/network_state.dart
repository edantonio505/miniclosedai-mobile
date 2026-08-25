import 'dart:async';

import 'package:flutter/foundation.dart';

import '../audio/device_speech.dart' show kUseDeviceAsr;
import '../data/api_client.dart';
import '../data/endpoints.dart';
import '../models/models.dart';
import '../models/network.dart';
import '../models/stream_frame.dart';
import 'bot_list_state.dart';

/// The compute mesh behind the server.
///
/// ## The one rule
///
/// **The phone measures exactly one thing: round-trip time to the gateway.**
/// Everything else on the Network screen is the gateway's report about itself.
/// Node health is `running` as the gateway reports it, never a probe from here
/// — a backend's `base_url` is written from the gateway's point of view, so
/// `http://localhost:11434` is localhost on the *server* and connecting to it
/// from the phone would measure something else entirely, or nothing at all.
///
/// Must-not-claim list, so nobody adds these later: per-node latency,
/// bandwidth, tokens/sec, GPU or VRAM, node geography, request counts, or any
/// wording implying the phone reached a node directly. The phone only ever
/// talks to `:8095`.
///
/// ## Why it is screen-owned
///
/// Same rule as ChatState and CallState: this can hold an SSE session (the
/// opt-in probe), so it is created in `NetworkScreen.initState` and disposed
/// in `dispose` rather than hanging off the `appState` singleton.
class NetworkState extends ChangeNotifier {
  NetworkState({required ApiClient api, required BotListState bots})
      : _api = api,
        _bots = bots;

  final ApiClient _api;
  final BotListState _bots;

  NetworkTopology? topology;
  bool loading = false;

  /// Fatal: there is nothing to draw.
  String? error;

  /// Partial: the graph is drawable but something is missing from it.
  String? warning;

  /// Wall time of the last successful refresh, for the Trace caption.
  int? refreshMs;

  // --- packet flight --------------------------------------------------------
  //
  // The state side only records WHICH path is lit and bumps a sequence number.
  // The animation itself lives in the widget, following mic_button.dart: a
  // controller that starts and stops on a transition rather than on every
  // build.

  /// Nodes the packet is currently visiting.
  List<int> flightNodeIds = const [];
  bool flightActive = false;

  /// Bumped on every start. A counter rather than a bool so two flights in a
  /// row restart the animation instead of being coalesced into one.
  int flightSeq = 0;

  // --- opt-in probe ---------------------------------------------------------

  bool probing = false;
  String? probeError;

  /// Time to first token from the last probe.
  int? probeTtftMs;
  int? probeNodeId;

  SseSession? _probeSession;
  bool _disposed = false;

  /// Loads the whole mesh.
  ///
  /// Set [trace] to fly packets for the duration of the fetch. That animation
  /// is not mime: `GET /api/models` genuinely makes the gateway fan out to
  /// every backend it knows, so packets travelling out and back depict the
  /// request that is actually in flight.
  Future<void> refresh({bool trace = false}) async {
    loading = true;
    error = null;
    warning = null;
    // A repeat Trace can light the path immediately; the first load has no
    // node list to light yet and starts the flight once backends land.
    if (trace && topology != null) {
      _startFlight(topology!.nodes.map((n) => n.id).toList());
    }
    _notify();

    final sw = Stopwatch()..start();

    // RTT first, and deliberately before the heavy calls, so the number
    // reflects an idle link rather than one saturated by the catalog fetch.
    final rtt = await _measureRtt();

    List<Backend> backends;
    try {
      backends = await _api.listBackends();
    } catch (e) {
      // No node list means no graph.
      error = describeNetworkError(e);
      loading = false;
      _stopFlight();
      _notify();
      return;
    }

    if (trace && topology == null) {
      _startFlight(backends.map((b) => b.id).toList());
      _notify();
    }

    // The catalog is optional: without it the mesh still draws, just without
    // model counts, and health falls back to the per-node status endpoint.
    var catalog = const <BackendCatalogEntry>[];
    try {
      catalog = await _api.listModelCatalog();
    } catch (e) {
      warning = 'Model catalog unavailable: ${describeNetworkError(e)}';
    }
    final catalogById = <int, BackendCatalogEntry>{
      for (final entry in catalog) entry.backend.id: entry,
    };

    // Voice nodes are absent from /api/models entirely, so their health has to
    // come from the per-node endpoint. Only the uncovered ones are probed —
    // typically three, hence a plain Future.wait rather than a work queue.
    final uncovered =
        backends.where((b) => !catalogById.containsKey(b.id)).toList();
    final statuses = <int, NodeHealth>{};
    await Future.wait(uncovered.map((b) async {
      try {
        statuses[b.id] = await _api.getBackendStatus(b.id);
      } catch (_) {
        // Leaves the node as unknown, which is the honest rendering.
      }
    }));

    final botCounts = await _botCountsByBackend();

    final nodes = <NetworkNode>[];
    for (final backend in backends) {
      final entry = catalogById[backend.id];
      final health = entry != null
          ? NodeHealth.from(enabled: backend.enabled, running: entry.running)
          : statuses[backend.id] ??
              NodeHealth.from(enabled: backend.enabled, running: null);
      nodes.add(NetworkNode(
        backend: backend,
        health: health,
        models: entry?.models ?? const <ModelInfo>[],
        botCount: botCounts.byBackend[backend.id] ?? 0,
      ));
    }
    nodes.sort(compareNodes);

    sw.stop();
    refreshMs = sw.elapsedMilliseconds;
    topology = NetworkTopology(
      edge: EdgeInfo(
        gatewayUrl: _api.baseUrl,
        gatewayRttMs: rtt,
        // Deliberately NOT DeviceSpeech.init(): that asks for the microphone,
        // and a read-only screen has no business triggering a permission
        // prompt. This reports how the app is built, which is what the chip
        // claims.
        deviceAsrAvailable: kUseDeviceAsr,
      ),
      nodes: nodes,
      fetchedAt: DateTime.now(),
      instanceName: _bots.instance?.displayName,
      unassignedBotCount: botCounts.unassigned,
    );
    loading = false;
    _stopFlight();
    _notify();
  }

  /// Re-reads one node's health, for the detail screen.
  Future<void> recheckNode(int id) async {
    final current = topology;
    if (current == null) return;
    try {
      final health = await _api.getBackendStatus(id);
      final updated = [
        for (final n in current.nodes) n.id == id ? n.copyWith(health: health) : n,
      ];
      topology = NetworkTopology(
        edge: current.edge,
        nodes: updated,
        fetchedAt: DateTime.now(),
        instanceName: current.instanceName,
        unassignedBotCount: current.unassignedBotCount,
      );
      _notify();
    } catch (e) {
      warning = describeNetworkError(e);
      _notify();
    }
  }

  /// Sends one real inference request to [bot] and times the first token.
  ///
  /// Unlike Trace, this hits a model. `persist` and `include_history` are sent
  /// explicitly as false — they are the documented defaults, but a demo that
  /// writes to someone's conversation is not a demo you want to give twice, so
  /// they are stated rather than assumed. The generation is cancelled as soon
  /// as the first token lands.
  Future<void> probeNode({required NetworkNode node, required Bot bot}) async {
    if (probing) return;
    probing = true;
    probeError = null;
    probeTtftMs = null;
    probeNodeId = node.id;
    _startFlight([node.id]);
    _notify();

    final sw = Stopwatch()..start();
    try {
      final session = _probeSession = await _api.openSse(
        'POST',
        Endpoints.chatStream(bot.id),
        body: {
          'message': 'Reply with one short word.',
          'persist': false,
          'include_history': false,
        },
      );
      await for (final raw in session.events) {
        final frame = StreamFrame.parse(raw);
        if (frame.kind == FrameKind.chunk) {
          sw.stop();
          probeTtftMs = sw.elapsedMilliseconds;
          break;
        }
        if (frame.kind == FrameKind.error) {
          probeError = frame.text ?? 'The node returned an error.';
          break;
        }
        if (frame.kind == FrameKind.end) break;
      }
    } on ApiException catch (e) {
      probeError = e.isGenerationInFlight
          ? 'That bot is already generating — try again in a moment.'
          : e.message;
    } catch (e) {
      probeError = describeNetworkError(e);
    } finally {
      await _closeProbe();
      // The reply is abandoned rather than left running on the node.
      try {
        await _api.cancelGeneration(bot.id);
      } catch (_) {}
      probing = false;
      _stopFlight();
      _notify();
    }
  }

  // --- internals ------------------------------------------------------------

  /// Three samples, first discarded.
  ///
  /// `HttpCore.raw.idleTimeout` is 3s by design, so the first request after any
  /// pause pays a fresh TCP+TLS handshake and would report a round trip several
  /// times the real one.
  Future<int?> _measureRtt() async {
    final samples = <int>[];
    for (var i = 0; i < 3; i++) {
      try {
        final d = await _api.pingGateway();
        if (i > 0) samples.add(d.inMilliseconds);
      } catch (_) {
        return null;
      }
    }
    if (samples.isEmpty) return null;
    return samples.reduce((a, b) => a < b ? a : b);
  }

  Future<_BotCounts> _botCountsByBackend() async {
    var bots = _bots.bots;
    if (bots.isEmpty) {
      try {
        bots = await _api.listBots();
      } catch (e) {
        warning ??= 'Bot counts unavailable: ${describeNetworkError(e)}';
        return const _BotCounts({}, 0);
      }
    }
    final byBackend = <int, int>{};
    var unassigned = 0;
    for (final bot in bots) {
      final id = bot.backendId;
      if (id == null) {
        // The server presumably falls back to some default backend, but it
        // does not say which — so these are counted at the gateway rather than
        // attributed to a node we guessed.
        unassigned++;
      } else {
        byBackend[id] = (byBackend[id] ?? 0) + 1;
      }
    }
    return _BotCounts(byBackend, unassigned);
  }

  void _startFlight(List<int> nodeIds) {
    flightNodeIds = nodeIds;
    flightActive = nodeIds.isNotEmpty;
    flightSeq++;
  }

  void _stopFlight() {
    flightActive = false;
    flightNodeIds = const [];
  }

  Future<void> _closeProbe() async {
    final session = _probeSession;
    _probeSession = null;
    if (session != null) await session.close();
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    // Exactly one place closes this session — leaked SSE sessions are this
    // app's most likely resource bug.
    unawaited(_closeProbe());
    super.dispose();
  }
}

class _BotCounts {
  const _BotCounts(this.byBackend, this.unassigned);
  final Map<int, int> byBackend;
  final int unassigned;
}
