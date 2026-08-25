import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart' show MediaType;

import '../models/models.dart';
import '../models/network.dart';
import 'endpoints.dart';
import 'http_core.dart';
import 'sse.dart';

/// HTTP client for the MiniClosedAI server.
///
/// Shape follows the house convention (`baseUrl` + `_headers(token)` +
/// `_decode` + [ApiException]) with one deliberate change: the base URL and
/// token are read **live** from settings rather than captured at construction.
/// Changing the server address in Settings therefore takes effect immediately,
/// with no client rebuild and nothing to invalidate.
///
/// Auth note: MiniClosedAI's authentication is opt-in and runs in "grace mode"
/// — an unauthenticated `/api/*` request is never rejected, just recorded
/// (app.py:249-254). So a 200 does NOT prove the token is right, or even that
/// one was needed. [SettingsState.testConnection] checks `/api/auth/state`
/// explicitly for that reason.
class ApiClient {
  ApiClient({required ServerConfig Function() config}) : _config = config;

  final ServerConfig Function() _config;

  ServerConfig get config => _config();
  String get baseUrl => config.baseUrl;

  Map<String, String> _headers({bool json = true}) {
    final token = config.token;
    return {
      if (json) 'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  // --- plain JSON -----------------------------------------------------------

  Future<dynamic> get(String path, {Duration? timeout}) =>
      _send('GET', path, timeout: timeout);

  Future<dynamic> post(String path,
          {Map<String, dynamic>? body, Duration? timeout}) =>
      _send('POST', path, body: body, timeout: timeout);

  Future<dynamic> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Duration? timeout,
  }) async {
    final request = await HttpCore.raw.openUrl(method, _uri(path));
    _headers().forEach(request.headers.set);
    if (body != null) {
      request.add(utf8.encode(jsonEncode(body)));
    }
    final response = await (timeout == null
        ? request.close()
        : request.close().timeout(timeout));
    final text = await _readBody(response);
    return _decode(response.statusCode, text);
  }

  static Future<String> _readBody(HttpClientResponse response) =>
      const Utf8Decoder(allowMalformed: true).bind(response).join();

  static dynamic _decode(int statusCode, String body) {
    if (statusCode >= 400) throw ApiException(statusCode, body);
    if (body.isEmpty) return null;
    try {
      return jsonDecode(body);
    } on FormatException catch (e) {
      // Reachable, answered 200, but isn't speaking JSON — almost always a
      // captive portal, a proxy error page, or the wrong port entirely.
      throw ApiException(statusCode, body, formatError: e);
    }
  }

  // --- typed reads ----------------------------------------------------------

  Future<List<Bot>> listBots() async {
    final data = await get(Endpoints.bots);
    if (data is! List) throw ApiException(200, 'Expected a list of bots.');
    return data
        .whereType<Map>()
        .map((e) => Bot.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  Future<Conversation> getBot(int id) async {
    final data = await get(Endpoints.bot(id));
    if (data is! Map) throw ApiException(200, 'Expected a bot object.');
    return Conversation.fromJson(data.cast<String, dynamic>());
  }

  Future<InstanceInfo> getInstance() async {
    final data = await get(Endpoints.instance,
        timeout: const Duration(seconds: 10));
    if (data is! Map) throw ApiException(200, 'Expected an instance object.');
    return InstanceInfo.fromJson(data.cast<String, dynamic>());
  }

  Future<AuthState> getAuthState() async {
    final data = await get(Endpoints.authState,
        timeout: const Duration(seconds: 10));
    if (data is! Map) throw ApiException(200, 'Expected an auth state object.');
    return AuthState.fromJson(data.cast<String, dynamic>());
  }

  /// Returns null when the server reports 404 — that is the documented "no
  /// voice backend configured" answer (app.py:4584), not a failure. Callers
  /// use null to hide voice UI.
  Future<List<Voice>?> listVoices() async {
    try {
      final data = await get(Endpoints.voices,
          timeout: const Duration(seconds: 15));
      if (data is! Map) return null;
      final raw = data['voices'];
      if (raw is! List) return <Voice>[];
      return raw
          .whereType<Map>()
          .map((e) => Voice.fromJson(e.cast<String, dynamic>()))
          .toList();
    } on ApiException catch (e) {
      if (e.statusCode == 404) return null;
      rethrow;
    }
  }

  /// The definitive "is this actually MiniClosedAI" check: the server builds
  /// its FastAPI app with `title="MiniClosedAI"` (app.py:117), and
  /// `/openapi.json` is auth-exempt. The payload is large, so this is only ever
  /// run on explicit user request.
  Future<bool> deepCheckIsMiniClosedAi() async {
    final data = await get(Endpoints.openapi,
        timeout: const Duration(seconds: 30));
    if (data is! Map) return false;
    final info = data['info'];
    if (info is! Map) return false;
    return info['title'] == 'MiniClosedAI';
  }

  // --- network topology (read-only) -----------------------------------------

  /// The complete node list, voice nodes included.
  ///
  /// [listModelCatalog] does NOT return `kind: voice` backends, so this is the
  /// only enumeration of the whole mesh — building the graph from the catalog
  /// alone silently drops every voice node.
  Future<List<Backend>> listBackends() async {
    final data = await get(Endpoints.backends,
        timeout: const Duration(seconds: 15));
    if (data is! List) throw ApiException(200, 'Expected a list of backends.');
    return data
        .whereType<Map>()
        .map((e) => Backend.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  /// The LLM nodes with their catalogs and health.
  ///
  /// The 30s timeout is not padding: the gateway answers this by fanning out
  /// to every backend it has, so one unreachable node costs whatever the
  /// server's own per-backend timeout is before this returns at all. Measured
  /// at ~1.1s against a healthy mesh with one node down.
  Future<List<BackendCatalogEntry>> listModelCatalog() async {
    final data = await get(Endpoints.models,
        timeout: const Duration(seconds: 30));
    if (data is! Map) throw ApiException(200, 'Expected a catalog object.');
    final raw = data['backends'];
    if (raw is! List) return const <BackendCatalogEntry>[];
    return raw
        .whereType<Map>()
        .map((e) => BackendCatalogEntry.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  /// Health for one node, as reported by the gateway.
  ///
  /// This is the gateway probing its own backend — the phone never touches a
  /// backend's address. Returns [NodeHealth.unknown] rather than throwing when
  /// the shape is unexpected, because an unknown node must not render as down.
  Future<NodeHealth> getBackendStatus(int id) async {
    final data = await get(Endpoints.backendStatus(id),
        timeout: const Duration(seconds: 10));
    if (data is! Map) return NodeHealth.unknown;
    final j = data.cast<String, dynamic>();
    return NodeHealth.from(
      enabled: asBool(j['enabled'], orElse: true),
      running: asBoolOrNull(j['running']),
    );
  }

  /// Round trip to the gateway, for the edge tier.
  ///
  /// Measures a *warm* connection, which is the honest number to show for a
  /// chat app that is already talking to the server. Note the first call after
  /// an idle gap pays a fresh TCP+TLS handshake, because `HttpCore.raw`
  /// deliberately keeps `idleTimeout` at 3s — callers discard the first sample.
  Future<Duration> pingGateway() async {
    final sw = Stopwatch()..start();
    await get(Endpoints.instance, timeout: const Duration(seconds: 5));
    sw.stop();
    return sw.elapsed;
  }

  Future<bool> cancelGeneration(int botId) async {
    final data = await post(Endpoints.generationCancel(botId));
    if (data is Map) return data['cancelled'] == true;
    return false;
  }

  /// Runs ASR on recorded audio and returns the text.
  ///
  /// Unlike [openMultipartSse] this is a plain request/response: the endpoint
  /// does no generation, so there is nothing to stream.
  Future<String?> transcribeAudio(
    int botId, {
    required List<int> audioBytes,
    String filename = 'voice.wav',
    String contentType = 'audio/wav',
  }) async {
    final request = http.MultipartRequest(
      'POST',
      _uri(Endpoints.voiceTranscribe(botId)),
    );
    final token = config.token;
    if (token != null && token.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $token';
    }
    request.headers['Accept'] = 'application/json';
    request.files.add(http.MultipartFile.fromBytes(
      'audio',
      audioBytes,
      filename: filename,
      contentType: _parseMediaType(contentType),
    ));

    final response = await HttpCore.multipart.send(request);
    final body = await response.stream.bytesToString();
    return extractTranscript(_decode(response.statusCode, body));
  }

  // --- SSE ------------------------------------------------------------------

  /// Opens a streaming endpoint.
  ///
  /// The status code is checked before any frame is parsed, because the server
  /// answers some requests to these paths with a plain JSON error instead of a
  /// stream — most importantly the 409 `generation_in_flight` on
  /// `/chat/stream` (app.py:4088-4102). Those surface as an [ApiException] the
  /// caller can inspect, rather than as a stream that mysteriously yields one
  /// unparseable frame.
  Future<SseSession> openSse(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final request = await HttpCore.raw.openUrl(method, _uri(path));
    _headers().forEach(request.headers.set);
    request.headers.set('Accept', 'text/event-stream');
    request.headers.set('Cache-Control', 'no-cache');
    if (body != null) {
      request.add(utf8.encode(jsonEncode(body)));
    }
    final response = await request.close();

    if (response.statusCode >= 400) {
      final text = await _readBody(response);
      throw ApiException(response.statusCode, text);
    }
    return SseSession._(response.statusCode, decodeSse(response));
  }

  /// Uploads recorded audio and streams the resulting turn.
  ///
  /// This is the one place `package:http` earns its keep: `MultipartRequest`
  /// handles boundary generation and part encoding, which is exactly the sort
  /// of byte-level work that fails silently when it can't be tested. It runs
  /// over an `IOClient` wrapping the same `HttpClient`, so the self-signed
  /// certificate policy still applies.
  ///
  /// Field names are fixed by the server (app.py:4684-4690): a required file
  /// part named `audio`, and an optional form field named `language`.
  Future<SseSession> openMultipartSse(
    String path, {
    required List<int> audioBytes,
    required String filename,
    required String contentType,
    String? language,
  }) async {
    final request = http.MultipartRequest('POST', _uri(path));
    final token = config.token;
    if (token != null && token.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $token';
    }
    request.headers['Accept'] = 'text/event-stream';
    if (language != null && language.isNotEmpty) {
      request.fields['language'] = language;
    }
    request.files.add(http.MultipartFile.fromBytes(
      'audio',
      audioBytes,
      filename: filename,
      contentType: _parseMediaType(contentType),
    ));

    final response = await HttpCore.multipart.send(request);
    if (response.statusCode >= 400) {
      final text = await response.stream.bytesToString();
      throw ApiException(response.statusCode, text);
    }
    return SseSession._(response.statusCode, decodeSse(response.stream));
  }

  /// The server forwards this content type straight to the ASR backend
  /// (app.py:4706-4707), so getting it wrong means a decode failure there
  /// rather than a local one. Falls back to null (which package:http renders
  /// as application/octet-stream) only if parsing somehow fails.
  static MediaType? _parseMediaType(String value) {
    try {
      return MediaType.parse(value);
    } catch (_) {
      return null;
    }
  }
}

/// A live SSE connection: the status code, the decoded frames, and a way to
/// hang up.
///
/// The session owns the subscription to the underlying byte stream rather than
/// handing it to the caller. Cancelling that subscription is what closes the
/// socket, so [close] is a real hang-up and not just a detached listener.
///
/// Every consumer must call [close] from a `finally` or `dispose` — an
/// abandoned session holds a socket open until the idle timeout. Leaked
/// sessions are the most likely resource bug in this app, so each state class
/// that opens one closes it in exactly one place.
///
/// Closing the socket does NOT necessarily stop the work: on the persisted
/// chat path the server generates in a detached task that survives the client
/// hanging up (app.py:4074-4113), which is what makes reattaching possible.
/// Use `POST /generation/cancel` when the intent is actually "stop".
class SseSession {
  SseSession._(this.statusCode, Stream<Map<String, dynamic>> source) {
    _subscription = source.listen(
      (event) {
        if (!_controller.isClosed) _controller.add(event);
      },
      onError: (Object e, StackTrace st) {
        if (!_controller.isClosed) _controller.addError(e, st);
      },
      onDone: () {
        if (!_controller.isClosed) _controller.close();
      },
      cancelOnError: false,
    );
  }

  final int statusCode;
  final StreamController<Map<String, dynamic>> _controller =
      StreamController<Map<String, dynamic>>();
  late final StreamSubscription<Map<String, dynamic>> _subscription;

  Stream<Map<String, dynamic>> get events => _controller.stream;

  bool _closed = false;
  bool get isClosed => _closed;

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _subscription.cancel();
    } catch (_) {
      // Best effort — the socket dies with the request either way.
    }
    if (!_controller.isClosed) await _controller.close();
  }
}

class ApiException implements Exception {
  ApiException(this.statusCode, this.body, {this.formatError});

  final int statusCode;
  final String body;

  /// Set when the server answered successfully but the body wasn't JSON —
  /// usually means this isn't a MiniClosedAI server.
  final FormatException? formatError;

  /// The server's structured error code, when it sent one.
  ///
  /// FastAPI wraps handler details under `detail`, so a raised
  /// `HTTPException(409, {"code": ...})` arrives as
  /// `{"detail": {"code": "generation_in_flight", "message": "…"}}`.
  String? get code {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final detail = decoded['detail'];
      if (detail is Map) return detail['code'] as String?;
      return null;
    } catch (_) {
      return null;
    }
  }

  /// A human-readable message, preferring the server's own wording.
  String get message {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final detail = decoded['detail'];
        if (detail is Map && detail['message'] is String) {
          return detail['message'] as String;
        }
        if (detail is String) return detail;
      }
    } catch (_) {
      // fall through to the raw body
    }
    if (body.isEmpty) return 'HTTP $statusCode';
    return body.length > 300 ? '${body.substring(0, 300)}…' : body;
  }

  bool get isGenerationInFlight => code == 'generation_in_flight';

  @override
  String toString() => 'ApiException($statusCode): $message';
}

/// Makes an `{error}` frame from a voice or call stream readable.
///
/// These frames carry whatever the server caught while proxying the voice
/// backend, which means raw `httpx` text — including, for an HTTP failure, a
/// trailing "For more information check: https://developer.mozilla.org/..."
/// line. Dumping that into a phone UI is useless: the user can't act on a
/// status-code explainer, and the one fact that matters (which stage failed,
/// and whether it's their side or the voice server's) is buried.
///
/// Stage prefixes come from app.py:4710-4795 — `ASR failed:`, `LLM setup:`,
/// `voice choice:`, `LLM/TTS stream:`, `TTS:`.
String describeVoiceError(String? raw) {
  if (raw == null || raw.trim().isEmpty) return 'The voice turn failed.';

  // Drop the MDN pointer and collapse the remains onto one line.
  var text = raw
      .replaceAll(RegExp(r'\s*For more information check:\s*\S+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  final isBadGateway =
      text.contains('502') || text.contains('all voice backends failed');
  final isTimeout =
      text.contains('timeout') || text.contains('ReadTimeout');

  if (text.startsWith('ASR failed')) {
    if (isBadGateway) {
      return 'The voice server could not transcribe your audio — its speech '
          'recognition is down (502). Text chat and the bot\'s voice still '
          'work; this bot\'s voice backend needs fixing, or point it at a '
          'different one.';
    }
    if (isTimeout) {
      return 'Transcription timed out. The voice server may be loading its '
          'speech model — try again in a moment.';
    }
    return 'Could not transcribe your audio. $text';
  }

  if (text.startsWith('TTS') || text.startsWith('LLM/TTS stream')) {
    // Not fatal: the reply text arrived, only a sentence failed to synthesise.
    return 'The reply came through, but part of it could not be spoken.';
  }

  if (text.startsWith('voice choice')) {
    return 'This bot\'s voice is not available on its voice backend. Pick a '
        'different voice for it in the MiniClosedAI web UI.';
  }

  if (text.startsWith('LLM setup')) {
    return 'The bot\'s model could not start. $text';
  }

  if (isBadGateway) {
    return 'The voice server rejected the request (502). It is reachable but '
        'its backend is not answering.';
  }

  return text;
}

/// Turns a thrown object into something worth showing a user.
///
/// The distinctions here are most of the value of the Settings screen: "no
/// route to host" and "TLS rejected" have completely different fixes, and a
/// generic "connection failed" sends people to check the wrong thing.
String describeNetworkError(Object error) {
  if (error is ApiException) {
    if (error.formatError != null) {
      return 'Reachable, but the response was not JSON — this may not be a '
          'MiniClosedAI server (check the port).';
    }
    if (error.statusCode == 401 || error.statusCode == 403) {
      return 'The server rejected the API token.';
    }
    if (error.statusCode == 404) {
      return 'Endpoint not found (404) — the server may be an older '
          'MiniClosedAI build.';
    }
    return error.message;
  }
  if (error is HandshakeException) {
    return 'TLS handshake failed. If this server uses a self-signed '
        'certificate, turn on "Allow self-signed certificates".';
  }
  if (error is SocketException) {
    final reason = error.osError?.message;
    return 'Could not reach the server${reason == null ? '' : ' ($reason)'}. '
        'Check the IP, the port, and that MiniClosedAI is running.';
  }
  if (error is HttpException) {
    return 'The connection failed unexpectedly. If the server uses HTTPS, '
        'make sure the scheme matches.';
  }
  if (error is TimeoutException) {
    return 'The server did not respond in time.';
  }
  if (error is FormatException) {
    return 'The response could not be parsed — this may not be a '
        'MiniClosedAI server.';
  }
  return error.toString();
}


/// Pulls the text out of an ASR response.
///
/// The endpoint's OpenAPI entry declares no response schema, so the key is not
/// contractual. `transcript` is what the voice SSE stream calls it and is
/// tried first; `text` is the obvious alternative. Anything else returns null
/// rather than a plausible-looking wrong string.
String? extractTranscript(dynamic json) {
  if (json is String) {
    final t = json.trim();
    return t.isEmpty ? null : t;
  }
  if (json is! Map) return null;
  for (final key in const ['transcript', 'text']) {
    final value = json[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
  }
  return null;
}
