/// Data models mirroring the MiniClosedAI server's JSON shapes.
///
/// Source of truth: /home/edgar/Desktop/miniclosedai/app.py
///
/// A "bot" in the UI is a row in the server's `conversations` table, so every
/// endpoint path uses `/api/conversations/{id}`. The naming here follows the
/// user-facing word (Bot) rather than the storage word.
///
/// House rule for this file: **every field the server can omit or null is
/// nullable or has a `?? default`, and nothing is ever bang-asserted (`!`).**
/// The server's own list endpoint selects an explicit column set while the
/// detail endpoint does `SELECT *`, so the two responses genuinely differ.
library;

import 'dart:convert';
import 'dart:typed_data';

// ---------------------------------------------------------------------------
// Timestamps
// ---------------------------------------------------------------------------

/// Parses the two different timestamp formats the server emits.
///
/// Row timestamps (`created_at`, `updated_at`) come from SQLite's
/// `datetime('now')` (db.py:50-51) and look like `"2026-07-31 22:10:03"` —
/// UTC, but with a space instead of `T` and **no** `Z`. `DateTime.parse`
/// handles the space, but without the `Z` it would read them as local time and
/// silently skew every "2 hours ago" label by the device's offset.
///
/// `edited_at` (app.py:2779) is different — it's already real ISO with a `Z`.
///
/// Returns null rather than throwing; every call site must tolerate null.
DateTime? parseServerTime(String? s) {
  if (s == null || s.isEmpty) return null;
  try {
    var t = s.trim();
    if (!t.contains('T')) t = t.replaceFirst(' ', 'T');
    final hasZone = t.endsWith('Z') || RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(t);
    if (!hasZone) t = '${t}Z';
    return DateTime.parse(t).toLocal();
  } catch (_) {
    return null;
  }
}

/// "just now" / "5m ago" / "3h ago" / "2d ago" / a date beyond a week.
String relativeTime(DateTime? t) {
  if (t == null) return '';
  final d = DateTime.now().difference(t);
  if (d.isNegative || d.inSeconds < 60) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes}m ago';
  if (d.inHours < 24) return '${d.inHours}h ago';
  if (d.inDays < 7) return '${d.inDays}d ago';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)}';
}

// ---------------------------------------------------------------------------
// Avatars
// ---------------------------------------------------------------------------

/// Decodes the server's inline `data:image/...;base64,...` avatar URLs.
///
/// Avatars ship inline in the bot LIST response (app.py:1818), 1-5 KB each, so
/// decoded bytes get cached on the model rather than re-decoded per frame.
///
/// Returns null for null input, a non-data URL, or malformed base64 — the
/// caller falls back to an initial-letter circle.
Uint8List? decodeDataUrl(String? dataUrl) {
  if (dataUrl == null || dataUrl.isEmpty) return null;
  try {
    final comma = dataUrl.indexOf(',');
    if (comma < 0) return null;
    if (!dataUrl.startsWith('data:')) return null;
    final payload = dataUrl.substring(comma + 1);
    if (payload.isEmpty) return null;
    return base64Decode(payload);
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------------------
// Server configuration
// ---------------------------------------------------------------------------

/// Where the MiniClosedAI server lives, plus how to talk to it.
///
/// Persisted to SharedPreferences by SettingsState. Immutable — mutate via
/// [copyWith] so the notifier can tell that something changed.
class ServerConfig {
  const ServerConfig({
    this.scheme = 'https',
    this.host = '',
    this.port = 8095,
    this.token,
    this.allowBadCert = true,
    this.stunUrl = defaultStunUrl,
    this.turnUrl,
    this.turnUsername,
    this.turnCredential,
  });

  /// The browser client uses this same STUN server (static/app.js:4461).
  static const String defaultStunUrl = 'stun:stun.l.google.com:19302';

  final String scheme; // 'http' | 'https'
  final String host;
  final int port;
  final String? token;

  /// On by default: MiniClosedAI's dev.sh serves HTTPS with a self-signed cert
  /// whose SAN covers localhost + one LAN IP, and a phone almost never connects
  /// by one of those.
  final bool allowBadCert;

  /// Blank means "no ICE servers" — correct for an air-gapped LAN, where
  /// waiting on a STUN server that can't be reached just costs 3 seconds.
  final String? stunUrl;

  /// TURN relay for call mode, e.g. `turn:relay.example.com:3478`.
  ///
  /// Only needed when calling from outside the voice server's network. A voice
  /// server advertises `host` candidates (its LAN IPs) and one `srflx`
  /// candidate (its router's NAT mapping). On WiFi the phone matches a host
  /// candidate and connects. On mobile data it can do neither: the srflx port
  /// is a fresh ephemeral mapping every call, and phones sit behind
  /// carrier-grade NAT — usually symmetric, which defeats hole punching.
  ///
  /// Configuring TURN here gives the PHONE a publicly reachable relay address
  /// of its own. The voice server can then send media to that address, which
  /// works even when the server advertises no relay candidate itself — one side
  /// holding a relay is enough to complete the connection.
  final String? turnUrl;
  final String? turnUsername;
  final String? turnCredential;

  bool get isConfigured => host.isNotEmpty;

  /// The `iceServers` list handed to `createPeerConnection`.
  ///
  /// STUN first so ICE still prefers a direct path; the relay is a fallback and
  /// only carries media when nothing better works, so a LAN call is unaffected.
  List<Map<String, dynamic>> get iceServers {
    final servers = <Map<String, dynamic>>[];
    if (stunUrl != null && stunUrl!.isNotEmpty) {
      servers.add({'urls': stunUrl});
    }
    // All three are required together — a TURN allocation without credentials
    // is rejected by the relay, and the resulting failure is indistinguishable
    // from having configured no TURN at all.
    if ((turnUrl ?? '').isNotEmpty &&
        (turnUsername ?? '').isNotEmpty &&
        (turnCredential ?? '').isNotEmpty) {
      servers.add({
        'urls': turnUrl,
        'username': turnUsername,
        'credential': turnCredential,
      });
    }
    return servers;
  }

  /// True when call mode can fall back to a relay.
  bool get hasTurn => iceServers.any(
      (s) => (s['urls'] as String?)?.startsWith(RegExp(r'turns?:')) ?? false);

  /// IPv6 literals need bracketing before they can go in a URL.
  String get _hostForUrl =>
      host.contains(':') && !host.startsWith('[') ? '[$host]' : host;

  String get baseUrl => '$scheme://$_hostForUrl:$port';

  ServerConfig copyWith({
    String? scheme,
    String? host,
    int? port,
    String? token,
    bool clearToken = false,
    bool? allowBadCert,
    String? stunUrl,
    bool clearStun = false,
    String? turnUrl,
    String? turnUsername,
    String? turnCredential,
    bool clearTurn = false,
  }) {
    return ServerConfig(
      scheme: scheme ?? this.scheme,
      host: host ?? this.host,
      port: port ?? this.port,
      token: clearToken ? null : (token ?? this.token),
      allowBadCert: allowBadCert ?? this.allowBadCert,
      stunUrl: clearStun ? null : (stunUrl ?? this.stunUrl),
      turnUrl: clearTurn ? null : (turnUrl ?? this.turnUrl),
      turnUsername: clearTurn ? null : (turnUsername ?? this.turnUsername),
      turnCredential:
          clearTurn ? null : (turnCredential ?? this.turnCredential),
    );
  }

  /// Turns whatever the user typed into a clean config.
  ///
  /// People paste `https://192.168.0.5:8095/` into the host field constantly,
  /// so absorb a scheme prefix, a `:port` suffix and trailing slashes rather
  /// than producing a base URL like `https://https://host:8095:8095`.
  static ServerConfig sanitize({
    required ServerConfig base,
    required String rawHost,
    required String rawPort,
    String? rawToken,
    String? rawStun,
    String? rawTurnUrl,
    String? rawTurnUsername,
    String? rawTurnCredential,
  }) {
    var scheme = base.scheme;
    var host = rawHost.trim();
    int? portFromHost;

    if (host.startsWith('http://')) {
      scheme = 'http';
      host = host.substring(7);
    } else if (host.startsWith('https://')) {
      scheme = 'https';
      host = host.substring(8);
    }

    // Strip any path/query the paste dragged along.
    final slash = host.indexOf('/');
    if (slash >= 0) host = host.substring(0, slash);

    // A trailing :port — but don't mistake a bare IPv6 literal for one.
    // Bracketed IPv6 ("[::1]:8095") is unambiguous; unbracketed is left alone.
    if (host.startsWith('[')) {
      final close = host.indexOf(']');
      if (close >= 0 && close + 1 < host.length && host[close + 1] == ':') {
        portFromHost = int.tryParse(host.substring(close + 2));
        host = host.substring(1, close);
      } else if (close >= 0) {
        host = host.substring(1, close);
      }
    } else if (':'.allMatches(host).length == 1) {
      final parts = host.split(':');
      final maybePort = int.tryParse(parts[1]);
      if (maybePort != null) {
        portFromHost = maybePort;
        host = parts[0];
      }
    }

    final typedPort = int.tryParse(rawPort.trim());
    final port = portFromHost ?? typedPort ?? base.port;

    final token = rawToken?.trim();
    final stun = rawStun?.trim();
    final turn = rawTurnUrl?.trim();
    final turnUser = rawTurnUsername?.trim();
    final turnPass = rawTurnCredential?.trim();

    String? orNull(String? v) => (v == null || v.isEmpty) ? null : v;

    return ServerConfig(
      scheme: scheme,
      host: host,
      port: (port > 0 && port <= 65535) ? port : base.port,
      token: orNull(token),
      allowBadCert: base.allowBadCert,
      stunUrl: orNull(stun),
      turnUrl: orNull(turn),
      turnUsername: orNull(turnUser),
      turnCredential: orNull(turnPass),
    );
  }
}

// ---------------------------------------------------------------------------
// Bots
// ---------------------------------------------------------------------------

/// One row of `GET /api/conversations` (app.py:1818).
///
/// The list endpoint selects an explicit column subset — notably there is no
/// `messages` and no `generating` here. Open the bot for those.
class Bot {
  Bot({
    required this.id,
    required this.title,
    this.model,
    this.backendId,
    this.avatar,
    this.appId,
    this.updatedAt,
  });

  final int id;
  final String title;
  final String? model;
  final int? backendId;
  final String? avatar;
  final int? appId;
  final DateTime? updatedAt;

  /// Decoded lazily, then cached — the list rebuilds on every scroll frame.
  Uint8List? _avatarBytes;
  bool _avatarDecoded = false;
  Uint8List? get avatarBytes {
    if (!_avatarDecoded) {
      _avatarBytes = decodeDataUrl(avatar);
      _avatarDecoded = true;
    }
    return _avatarBytes;
  }

  static Bot fromJson(Map<String, dynamic> j) {
    return Bot(
      id: (j['id'] as num).toInt(),
      title: (j['title'] as String?)?.trim().isNotEmpty == true
          ? j['title'] as String
          : 'Untitled bot',
      model: j['model'] as String?,
      backendId: (j['backend_id'] as num?)?.toInt(),
      avatar: j['avatar'] as String?,
      appId: (j['app_id'] as num?)?.toInt(),
      updatedAt: parseServerTime(j['updated_at'] as String?),
    );
  }
}

/// The full `GET /api/conversations/{id}` payload (app.py:1849).
class Conversation {
  Conversation({
    required this.id,
    required this.title,
    required this.messages,
    required this.generating,
    this.model,
    this.systemPrompt,
    this.avatar,
    this.voiceSettings,
    this.updatedAt,
  });

  final int id;
  final String title;
  final List<ChatMessage> messages;

  /// The ONLY signal that a reply is currently streaming server-side
  /// (app.py:1858-1861). Survives a client restart, which is the point.
  final bool generating;

  final String? model;
  final String? systemPrompt;
  final String? avatar;
  final VoiceSettings? voiceSettings;
  final DateTime? updatedAt;

  static Conversation fromJson(Map<String, dynamic> j) {
    final rawMessages = j['messages'];
    return Conversation(
      id: (j['id'] as num).toInt(),
      title: (j['title'] as String?) ?? 'Untitled bot',
      messages: rawMessages is List
          ? rawMessages
              .whereType<Map>()
              .map((m) => ChatMessage.fromJson(m.cast<String, dynamic>()))
              .toList()
          : <ChatMessage>[],
      generating: j['generating'] == true,
      model: j['model'] as String?,
      systemPrompt: j['system_prompt'] as String?,
      avatar: j['avatar'] as String?,
      voiceSettings: j['voice_settings'] is Map
          ? VoiceSettings.fromJson(
              (j['voice_settings'] as Map).cast<String, dynamic>())
          : null,
      updatedAt: parseServerTime(j['updated_at'] as String?),
    );
  }
}

/// A bot's saved voice preferences (db.py:49, `NOT NULL DEFAULT '{}'`).
///
/// All three keys are optional and the server resolves its own fallbacks
/// (app.py:4486, 4525), so the client can simply pass what it has — including
/// nothing at all.
class VoiceSettings {
  const VoiceSettings({this.voiceId, this.voiceBackendId, this.language});

  final String? voiceId;
  final int? voiceBackendId;
  final String? language;

  static VoiceSettings fromJson(Map<String, dynamic> j) => VoiceSettings(
        voiceId: j['voice_id'] as String?,
        voiceBackendId: (j['voice_backend_id'] as num?)?.toInt(),
        language: j['language'] as String?,
      );
}

// ---------------------------------------------------------------------------
// Messages
// ---------------------------------------------------------------------------

/// One persisted turn.
///
/// **`content` is polymorphic.** For a plain turn it's a String; once a turn
/// carries attachments the server rewrites it into an OpenAI-style parts array
/// and adds a `display_text` holding what the user actually typed
/// (app.py:3633-3696). Casting `content` with `as String` is the single most
/// likely runtime crash in this app — [displayText] resolves all four shapes.
class ChatMessage {
  ChatMessage({
    required this.role,
    required this.displayText,
    this.attachments = const [],
    this.imagePartCount = 0,
    this.edited = false,
    this.editedAt,
    this.raw,
  });

  final String role; // 'user' | 'assistant'
  final String displayText;
  final List<AttachmentMeta> attachments;

  /// Inline images are the user's *original* uploads and can be large, so v1
  /// shows a count chip rather than rendering them.
  final int imagePartCount;

  final bool edited;
  final DateTime? editedAt;

  /// Kept for debugging; nothing renders from it.
  final Map<String, dynamic>? raw;

  bool get isUser => role == 'user';

  static ChatMessage fromJson(Map<String, dynamic> j) {
    final content = j['content'];
    String text = '';
    var imageCount = 0;

    // Priority order matters: display_text is the server's own answer to
    // "what did the human actually type", with the [Attached: …] preamble
    // already stripped (app.py:3692).
    final display = j['display_text'];
    if (display is String && display.isNotEmpty) {
      text = display;
    } else if (content is String) {
      text = content;
    } else if (content is List) {
      final buf = <String>[];
      for (final part in content) {
        if (part is! Map) continue;
        final type = part['type'];
        if (type == 'text') {
          final t = part['text'];
          if (t is String && t.isNotEmpty) buf.add(t);
        } else if (type == 'image_url') {
          imageCount++;
        }
      }
      text = buf.join('\n\n');
    }

    final rawAttachments = j['attachments'];
    final attachments = rawAttachments is List
        ? rawAttachments
            .whereType<Map>()
            .map((a) => AttachmentMeta.fromJson(a.cast<String, dynamic>()))
            .toList()
        : <AttachmentMeta>[];

    return ChatMessage(
      role: (j['role'] as String?) ?? 'assistant',
      displayText: text,
      attachments: attachments,
      imagePartCount: imageCount,
      edited: j['edited'] == true,
      editedAt: parseServerTime(j['edited_at'] as String?),
      raw: j,
    );
  }

  /// A locally-created turn that hasn't round-tripped through the server yet.
  factory ChatMessage.local({required String role, required String text}) =>
      ChatMessage(role: role, displayText: text);
}

/// Attachment metadata the server records alongside a turn (app.py:3660-3680).
class AttachmentMeta {
  const AttachmentMeta({
    required this.name,
    this.kind,
    this.pageCount,
    this.charCount,
    this.truncated = false,
    this.mime,
  });

  final String name;
  final String? kind; // 'pdf' | 'image' | 'text' | …
  final int? pageCount;
  final int? charCount;
  final bool truncated;
  final String? mime;

  static AttachmentMeta fromJson(Map<String, dynamic> j) => AttachmentMeta(
        name: (j['name'] as String?) ?? 'attachment',
        kind: j['kind'] as String?,
        pageCount: (j['page_count'] as num?)?.toInt(),
        charCount: (j['char_count'] as num?)?.toInt(),
        truncated: j['truncated'] == true,
        mime: j['mime'] as String?,
      );
}

// ---------------------------------------------------------------------------
// Voices & instance
// ---------------------------------------------------------------------------

/// One entry from `GET /api/voices` (app.py:4554).
///
/// `id` alone is NOT unique across backends — the browser keys its picker as
/// `"$backendId:$id"` and so do we.
class Voice {
  const Voice({
    required this.id,
    required this.name,
    this.language,
    this.gender,
    this.backendId,
    this.backendName,
  });

  final String id;
  final String name;
  final String? language;
  final String? gender;
  final int? backendId;
  final String? backendName;

  String get key => '${backendId ?? 0}:$id';

  static Voice fromJson(Map<String, dynamic> j) => Voice(
        id: (j['id'] as String?) ?? '',
        name: (j['name'] as String?) ?? (j['id'] as String?) ?? 'voice',
        language: j['language'] as String?,
        gender: j['gender'] as String?,
        backendId: (j['backend_id'] as num?)?.toInt(),
        backendName: j['backend_name'] as String?,
      );
}

/// `GET /api/instance` (app.py:2092) — both fields may be empty strings.
class InstanceInfo {
  const InstanceInfo({this.name, this.description});

  final String? name;
  final String? description;

  /// Falls back to the product name so it can go straight into an app bar.
  String get displayName =>
      (name != null && name!.trim().isNotEmpty) ? name!.trim() : 'MiniClosedAI';

  static InstanceInfo fromJson(Map<String, dynamic> j) => InstanceInfo(
        name: j['name'] as String?,
        description: j['description'] as String?,
      );
}

/// `GET /api/auth/state` (app.py:308) — auth-exempt, so it always answers.
///
/// [enabled] true with no token configured is the "grace mode" trap: requests
/// still succeed (app.py:249-254), they're just logged as needing attention. A
/// 200 response proves nothing about whether you're authenticated.
class AuthState {
  const AuthState({this.enabled = false, this.loggedIn = false, this.username});

  final bool enabled;
  final bool loggedIn;
  final String? username;

  static AuthState fromJson(Map<String, dynamic> j) => AuthState(
        enabled: j['enabled'] == true,
        loggedIn: j['logged_in'] == true,
        username: j['username'] as String?,
      );
}
