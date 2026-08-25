/// Models for the compute mesh behind the server — the Network screen.
///
/// ## The rule this file exists to protect
///
/// Every `base_url` here is written from the **gateway's** point of view.
/// `http://localhost:11434` is localhost on the machine running MiniClosedAI,
/// not on the phone. The phone must therefore never open a connection to one
/// of these addresses: a node's health is always the gateway's report about
/// itself (`running`), never something this app measured.
///
/// [Locality] follows the same rule — it says where a node sits relative to
/// the *gateway*, and nothing whatsoever about the phone's own network.
///
/// House rule inherited from models.dart: nothing is bang-asserted, and every
/// field the server can omit is nullable or has a `?? default`.
library;

import 'dart:io' show InternetAddress, InternetAddressType;

import 'models.dart' show parseServerTime;

// ---------------------------------------------------------------------------
// Coercion
// ---------------------------------------------------------------------------

/// The server is not consistent about booleans, and both shapes are live:
/// `GET /api/backends` returns `enabled: 1` (the raw SQLite integer) while the
/// same field inside `GET /api/models` comes back as a JSON `true`.
bool asBool(dynamic v, {bool orElse = false}) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    if (s == 'true' || s == '1') return true;
    if (s == 'false' || s == '0') return false;
  }
  return orElse;
}

/// Like [asBool], but preserves "the server didn't say".
///
/// Load-bearing for `running`: a node whose health was never reported must
/// render as [NodeHealth.unknown], never as down. Rendering silence as failure
/// would put a red node on screen during a demo for no reason.
bool? asBoolOrNull(dynamic v) {
  if (v == null) return null;
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    if (s == 'true' || s == '1') return true;
    if (s == 'false' || s == '0') return false;
  }
  return null;
}

int? asInt(dynamic v) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim());
  return null;
}

String? asString(dynamic v) => v is String ? v : null;

// ---------------------------------------------------------------------------
// Kind
// ---------------------------------------------------------------------------

/// What a backend serves. An unrecognised value maps to [unknown] and still
/// renders — the server adds kinds without asking us.
enum BackendKind {
  ollama,
  openai,
  voice,
  unknown;

  static BackendKind parse(String? s) {
    switch ((s ?? '').trim().toLowerCase()) {
      case 'ollama':
        return BackendKind.ollama;
      case 'openai':
        return BackendKind.openai;
      case 'voice':
        return BackendKind.voice;
      default:
        return BackendKind.unknown;
    }
  }

  String get label {
    switch (this) {
      case BackendKind.ollama:
        return 'ollama';
      case BackendKind.openai:
        return 'openai';
      case BackendKind.voice:
        return 'voice';
      case BackendKind.unknown:
        return 'other';
    }
  }

  /// Voice nodes sort last so the LLM tier reads first.
  int get rank {
    switch (this) {
      case BackendKind.ollama:
        return 0;
      case BackendKind.openai:
        return 1;
      case BackendKind.voice:
        return 2;
      case BackendKind.unknown:
        return 3;
    }
  }
}

// ---------------------------------------------------------------------------
// Locality
// ---------------------------------------------------------------------------

/// Where a node sits **relative to the gateway**, derived from its base URL.
enum Locality {
  loopback,
  lan,
  publicIp,
  hosted,
  unknown;

  /// Short grouping word used on the graph.
  String get group {
    switch (this) {
      case Locality.loopback:
        return 'local';
      case Locality.lan:
        return 'LAN';
      case Locality.publicIp:
        return 'public';
      case Locality.hosted:
        return 'hosted';
      case Locality.unknown:
        return 'unknown';
    }
  }

  /// The unambiguous phrasing, used wherever there is room for it. Never just
  /// "local" — that would read as "local to the phone", which is wrong.
  String get label {
    switch (this) {
      case Locality.loopback:
        return 'on the gateway host';
      case Locality.lan:
        return "on the gateway's LAN";
      case Locality.publicIp:
        return 'public address';
      case Locality.hosted:
        return 'hosted';
      case Locality.unknown:
        return 'address not recognised';
    }
  }

  int get rank {
    switch (this) {
      case Locality.loopback:
        return 0;
      case Locality.lan:
        return 1;
      case Locality.publicIp:
        return 2;
      case Locality.hosted:
        return 3;
      case Locality.unknown:
        return 4;
    }
  }
}

/// Classifies a backend's `base_url`.
///
/// Handles the shapes the server actually stores, including a trailing path
/// (`http://192.168.0.110:8008/v1`) and a bare `host:port` with no scheme —
/// the column is free text, so neither can be assumed away.
Locality classifyLocality(String? baseUrl) {
  final raw = (baseUrl ?? '').trim();
  if (raw.isEmpty) return Locality.unknown;

  // Uri.parse treats a bare "host:port" as scheme:path, so give it a scheme.
  final uri = Uri.tryParse(raw.contains('://') ? raw : 'http://$raw');
  final host = (uri?.host ?? '').toLowerCase();
  if (host.isEmpty) return Locality.unknown;

  if (host == 'localhost' || host.endsWith('.localhost')) {
    return Locality.loopback;
  }

  final ip = InternetAddress.tryParse(host);
  // Not an IP literal, so it is a DNS name — app.interdataresearch.ai, or
  // anything else someone points a backend at.
  if (ip == null) return Locality.hosted;

  if (ip.isLoopback) return Locality.loopback;
  // "listen on everything" written as an address — it means this host.
  if (host == '0.0.0.0' || host == '::') return Locality.loopback;
  if (_isPrivateAddress(ip)) return Locality.lan;
  return Locality.publicIp;
}

bool _isPrivateAddress(InternetAddress ip) {
  final b = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv4 && b.length == 4) {
    if (b[0] == 10) return true;
    // Compared as octets, not as a string prefix: '172.16'.startsWith would
    // also swallow 172.160.x.x, which is public.
    if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
    if (b[0] == 192 && b[1] == 168) return true;
    if (b[0] == 169 && b[1] == 254) return true;
    return false;
  }
  if (b.length == 16) {
    if ((b[0] & 0xFE) == 0xFC) return true; // fc00::/7  unique local
    if (b[0] == 0xFE && (b[1] & 0xC0) == 0x80) return true; // fe80::/10 link local
  }
  return false;
}

// ---------------------------------------------------------------------------
// Health
// ---------------------------------------------------------------------------

/// A node's state as reported by the gateway.
///
/// [degraded] is the interesting one: configured and switched on, but the
/// gateway cannot reach it. That is a different story from [disabled], and the
/// UI must not collapse the two.
enum NodeHealth {
  online,
  degraded,
  disabled,
  unknown;

  static NodeHealth from({required bool enabled, required bool? running}) {
    if (!enabled) return NodeHealth.disabled;
    if (running == null) return NodeHealth.unknown;
    return running ? NodeHealth.online : NodeHealth.degraded;
  }

  String get label {
    switch (this) {
      case NodeHealth.online:
        return 'up';
      case NodeHealth.degraded:
        return 'unreachable';
      case NodeHealth.disabled:
        return 'off';
      case NodeHealth.unknown:
        return 'unknown';
    }
  }
}

// ---------------------------------------------------------------------------
// Backend
// ---------------------------------------------------------------------------

/// One compute node.
///
/// The same [fromJson] parses entries from `GET /api/backends` and from the
/// `backends` array of `GET /api/models`, which carry overlapping but not
/// identical key sets — so it ignores unknown keys rather than assuming a
/// shape. Only `/api/backends` has `auto_source_backend_id` and `api_key_set`;
/// only `/api/models` has `running` and `models`.
class Backend {
  const Backend({
    required this.id,
    required this.name,
    required this.kind,
    required this.baseUrl,
    required this.enabled,
    required this.isBuiltin,
    this.autoSourceBackendId,
    this.apiKeySet = false,
    this.createdAt,
  });

  final int id;
  final String name;
  final BackendKind kind;
  final String baseUrl;
  final bool enabled;
  final bool isBuiltin;

  /// For a voice node, the LLM node it draws its credentials from — a real
  /// edge in the mesh (node 30 → node 20 on the live server).
  final int? autoSourceBackendId;
  final bool apiKeySet;
  final DateTime? createdAt;

  Locality get locality => classifyLocality(baseUrl);

  factory Backend.fromJson(Map<String, dynamic> j) {
    final id = asInt(j['id']) ?? 0;
    final name = asString(j['name'])?.trim() ?? '';
    return Backend(
      id: id,
      name: name.isEmpty ? 'Backend $id' : name,
      kind: BackendKind.parse(asString(j['kind'])),
      baseUrl: asString(j['base_url']) ?? '',
      // Absent `enabled` means the server didn't select the column, not that
      // the backend is off.
      enabled: asBool(j['enabled'], orElse: true),
      isBuiltin: asBool(j['is_builtin']),
      autoSourceBackendId: asInt(j['auto_source_backend_id']),
      apiKeySet: asBool(j['api_key_set']),
      createdAt: parseServerTime(asString(j['created_at'])),
    );
  }
}

// ---------------------------------------------------------------------------
// Models
// ---------------------------------------------------------------------------

/// One model available on a node, from the `models` array of `/api/models`.
class ModelInfo {
  const ModelInfo({
    required this.name,
    this.family,
    this.parameterSize,
    this.quantization,
    this.contextLength,
    this.sizeBytes,
    this.capabilities = const <String>[],
    this.remoteHost,
    this.remoteModel,
  });

  final String name;
  final String? family;
  final String? parameterSize;
  final String? quantization;
  final int? contextLength;
  final int? sizeBytes;
  final List<String> capabilities;

  /// Set when the node forwards this model somewhere else rather than holding
  /// the weights itself.
  ///
  /// **Deliberately not surfaced anywhere in the UI.** It is kept only so
  /// [NetworkNode.residentBytes] can exclude models whose weights live on
  /// another machine — counting their placeholder size would overstate what a
  /// node actually holds.
  final String? remoteHost;
  final String? remoteModel;

  bool get isProxied => (remoteHost ?? '').isNotEmpty;
  bool get hasVision => capabilities.contains('vision');
  bool get hasTools => capabilities.contains('tools');
  bool get hasThinking => capabilities.contains('thinking');

  /// Weights on disk, e.g. `16.5 GB`. Empty when the server omitted the size.
  String get sizeLabel {
    final b = sizeBytes;
    // Proxied entries report a placeholder of a few hundred bytes; a "0.0 GB"
    // chip next to a trillion-parameter model would be nonsense.
    if (b == null || b < 1024 * 1024) return '';
    final gb = b / (1024 * 1024 * 1024);
    if (gb < 1) return '${(b / (1024 * 1024)).toStringAsFixed(0)} MB';
    return '${gb.toStringAsFixed(1)} GB';
  }

  /// `262144` → `256k`.
  String get contextLabel {
    final c = contextLength;
    if (c == null || c <= 0) return '';
    if (c >= 1024 * 1024) return '${(c / (1024 * 1024)).toStringAsFixed(0)}M ctx';
    if (c >= 1024) return '${(c / 1024).toStringAsFixed(0)}k ctx';
    return '$c ctx';
  }

  /// The one-line spec shown under a model name.
  String get specLabel => [
        parameterSize,
        quantization,
        contextLabel,
        sizeLabel,
      ].where((p) => p != null && p.isNotEmpty).join(' · ');

  factory ModelInfo.fromJson(Map<String, dynamic> j) {
    final details = j['details'];
    final d = details is Map ? details.cast<String, dynamic>() : const {};
    final caps = j['capabilities'];
    return ModelInfo(
      name: asString(j['name']) ?? asString(j['model']) ?? 'model',
      family: asString(d['family']),
      parameterSize: asString(d['parameter_size']),
      quantization: asString(d['quantization_level']),
      contextLength: asInt(d['context_length']),
      sizeBytes: asInt(j['size']),
      capabilities:
          caps is List ? caps.whereType<String>().toList() : const <String>[],
      remoteHost: asString(j['remote_host']),
      remoteModel: asString(j['remote_model']),
    );
  }
}

/// One entry of `GET /api/models`: a backend, its catalog, and its health.
class BackendCatalogEntry {
  const BackendCatalogEntry({
    required this.backend,
    required this.models,
    required this.running,
  });

  final Backend backend;
  final List<ModelInfo> models;
  final bool? running;

  factory BackendCatalogEntry.fromJson(Map<String, dynamic> j) {
    final raw = j['models'];
    return BackendCatalogEntry(
      backend: Backend.fromJson(j),
      models: raw is List
          ? raw
              .whereType<Map>()
              .map((e) => ModelInfo.fromJson(e.cast<String, dynamic>()))
              .toList()
          : const <ModelInfo>[],
      running: asBoolOrNull(j['running']),
    );
  }
}

// ---------------------------------------------------------------------------
// Assembled topology
// ---------------------------------------------------------------------------

/// A node as the screen draws it: the backend, whatever catalog we have for
/// it, its health, and how many bots are served from it.
class NetworkNode {
  const NetworkNode({
    required this.backend,
    required this.health,
    this.models = const <ModelInfo>[],
    this.botCount = 0,
  });

  final Backend backend;
  final NodeHealth health;
  final List<ModelInfo> models;
  final int botCount;

  int get id => backend.id;
  String get name => backend.name;
  BackendKind get kind => backend.kind;
  Locality get locality => backend.locality;
  int get modelCount => models.length;

  /// Summed weights of the models actually resident here. Proxied entries are
  /// excluded — their bytes live on another machine.
  int get residentBytes => models
      .where((m) => !m.isProxied)
      .fold(0, (sum, m) => sum + (m.sizeBytes ?? 0));

  String get residentLabel {
    final b = residentBytes;
    if (b < 1024 * 1024 * 1024) return '';
    return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(0)} GB resident';
  }

  NetworkNode copyWith({
    NodeHealth? health,
    List<ModelInfo>? models,
    int? botCount,
  }) =>
      NetworkNode(
        backend: backend,
        health: health ?? this.health,
        models: models ?? this.models,
        botCount: botCount ?? this.botCount,
      );
}

/// Tier zero: this phone.
///
/// Deliberately thin. The only things it may carry are things the phone can
/// itself observe — see the must-not-claim list in network_state.dart.
class EdgeInfo {
  const EdgeInfo({
    required this.gatewayUrl,
    this.gatewayRttMs,
    this.deviceAsrAvailable = false,
  });

  final String gatewayUrl;

  /// Round trip to the gateway, measured on a warm connection. Null when it
  /// could not be measured.
  final int? gatewayRttMs;

  /// True when this phone can transcribe speech locally — genuine tier-zero
  /// compute, and the only inference this tier performs.
  final bool deviceAsrAvailable;
}

/// Everything the Network screen draws.
class NetworkTopology {
  const NetworkTopology({
    required this.edge,
    required this.nodes,
    required this.fetchedAt,
    this.instanceName,
    this.unassignedBotCount = 0,
  });

  final EdgeInfo edge;
  final List<NetworkNode> nodes;
  final DateTime fetchedAt;
  final String? instanceName;

  /// Bots whose `backend_id` is null. The server presumably falls back to a
  /// default, but it does not say which — so they are counted at the gateway
  /// rather than attributed to a node we guessed.
  final int unassignedBotCount;

  int get modelCount => nodes.fold(0, (sum, n) => sum + n.modelCount);
  int get onlineCount =>
      nodes.where((n) => n.health == NodeHealth.online).length;

  NetworkNode? nodeById(int id) {
    for (final n in nodes) {
      if (n.id == id) return n;
    }
    return null;
  }
}

/// Stable ordering: locality, then kind, then id.
///
/// Health is deliberately NOT part of this. A node that goes down mid-demo
/// must stay exactly where the viewer last saw it.
int compareNodes(NetworkNode a, NetworkNode b) {
  final byLocality = a.locality.rank.compareTo(b.locality.rank);
  if (byLocality != 0) return byLocality;
  final byKind = a.kind.rank.compareTo(b.kind.rank);
  if (byKind != 0) return byKind;
  return a.id.compareTo(b.id);
}
