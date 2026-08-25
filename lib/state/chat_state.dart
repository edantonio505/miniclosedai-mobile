import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../data/api_client.dart';
import '../data/endpoints.dart';
import '../models/models.dart';
import '../models/stream_frame.dart';

/// One bot's conversation.
///
/// Created per ChatScreen and disposed with it — it owns a live SSE session,
/// and a leaked one holds a socket open until the idle timeout.
///
/// ## The one rule that keeps this simple
///
/// **On every `{end}` frame, drop the streaming overlay and re-fetch the
/// conversation.** The server always finishes persisting before it emits `end`
/// — on the chat path, the voice path (app.py:4788-4795) and the call relay
/// path (app.py:5205-5213) alike. So the server's copy is authoritative the
/// instant `end` arrives, and there is never a need to merge streamed text into
/// the message list or de-duplicate anything client-side.
class ChatState extends ChangeNotifier {
  ChatState({required this.bot, required ApiClient api}) : _api = api;

  final Bot bot;
  final ApiClient _api;

  /// Server truth. Replaced wholesale on every refetch.
  List<ChatMessage> messages = const [];

  /// The turn being typed/sent, shown optimistically before the server has it.
  String? pendingUserText;

  /// Thumbnails for the images going up with [pendingUserText], so the pending
  /// bubble shows the photo rather than a bare caption while it uploads.
  List<Uint8List> pendingImages = const [];

  /// Live overlay for the reply currently streaming.
  String streamingText = '';
  String thinkingText = '';
  bool thinkingTruncated = false;

  bool generating = false;
  bool loading = false;
  String? error;

  /// Set when a send was refused because another reply was already streaming.
  /// The composer restores the user's text and offers to stop the other reply.
  String? conflictNotice;

  /// Text handed back to the composer after a refused send, so the user's
  /// typing is never lost to a conflict they did not cause.
  String? restoredText;

  /// Attachments handed back with [restoredText].
  List<OutgoingAttachment> restoredAttachments = const [];

  SseSession? _session;
  StreamSubscription<Map<String, dynamic>>? _subscription;

  bool _disposed = false;

  bool get hasStreamingContent =>
      streamingText.isNotEmpty || thinkingText.isNotEmpty;

  bool get busy => generating || pendingUserText != null;

  // --- lifecycle ------------------------------------------------------------

  /// Loads history and, if the server is mid-reply, attaches to it.
  Future<void> open() async {
    loading = true;
    error = null;
    _safeNotify();
    try {
      final conversation = await _api.getBot(bot.id);
      messages = conversation.messages;
      loading = false;
      _safeNotify();

      // `generating` is the ONLY signal that a reply is in flight
      // (app.py:1858-1861). It survives an app restart, which is exactly why
      // it exists — reconnect rather than showing a truncated conversation.
      if (conversation.generating) {
        await attachToInFlight();
      }
    } catch (e) {
      loading = false;
      error = describeNetworkError(e);
      _safeNotify();
    }
  }

  Future<void> refetch() async {
    try {
      final conversation = await _api.getBot(bot.id);
      messages = conversation.messages;
      _safeNotify();
    } catch (_) {
      // A failed refetch leaves the last known history on screen, which is
      // better than blanking a conversation the user is reading.
    }
  }

  // --- sending --------------------------------------------------------------

  /// Sends a turn and streams the reply.
  ///
  /// The request body carries at most four keys. `ConversationChatRequest` is
  /// declared `extra="forbid"` (app.py:617-653), so one stray field is a 422 —
  /// and model, system prompt and sampling parameters must NOT be sent at all,
  /// because the bot owns them.
  ///
  /// [attachments] ride inline as data URLs; there is no upload endpoint. The
  /// key is omitted entirely when there are none, so an ordinary turn puts
  /// exactly the same bytes on the wire as it always did.
  Future<void> send(
    String text, {
    List<OutgoingAttachment> attachments = const [],
  }) async {
    final trimmed = text.trim();
    // An image on its own is a legitimate turn — "what is this?" is implied,
    // and the bot's system prompt usually says it.
    if ((trimmed.isEmpty && attachments.isEmpty) || busy) return;

    conflictNotice = null;
    error = null;
    pendingUserText = trimmed;
    pendingImages = [for (final a in attachments) a.bytes];
    streamingText = '';
    thinkingText = '';
    thinkingTruncated = false;
    generating = true;
    _safeNotify();

    try {
      final session = await _api.openSse(
        'POST',
        Endpoints.chatStream(bot.id),
        body: {
          'message': trimmed,
          'persist': true,
          // Without this the server treats each turn as a one-shot function
          // call and the bot forgets everything said before it.
          'include_history': true,
          if (attachments.isNotEmpty)
            'attachments': [for (final a in attachments) a.toJson()],
        },
      );
      _consume(session);
    } on ApiException catch (e) {
      if (e.isGenerationInFlight) {
        await _handleConflict(trimmed, attachments);
      } else {
        _failTurn(describeNetworkError(e));
      }
    } catch (e) {
      _failTurn(describeNetworkError(e));
    }
  }

  /// A 409 means a different reply was already streaming on this bot.
  ///
  /// Critically, the user's message was **not** persisted — the server raises
  /// before appending it (app.py:4088-4111). So the text is handed back to the
  /// composer rather than silently dropped, and we attach to the reply that is
  /// actually running.
  ///
  /// `reattach: true` is deliberately NOT used to retry a fresh message. The
  /// server's own comment (app.py:4093-4097) says that path either drops the
  /// new message or interleaves two generations onto one buffer.
  Future<void> _handleConflict(
    String unsentText,
    List<OutgoingAttachment> unsentAttachments,
  ) async {
    pendingUserText = null;
    pendingImages = const [];
    restoredText = unsentText;
    // Handed back alongside the text, or the user would have to photograph the
    // document again to retry a turn that was never sent.
    restoredAttachments = unsentAttachments;
    conflictNotice =
        'A reply was already in progress, so your message was not sent. '
        'It has been put back in the box.';
    _safeNotify();
    await attachToInFlight();
  }

  void consumeRestoredText() {
    restoredText = null;
    restoredAttachments = const [];
  }

  void dismissConflictNotice() {
    conflictNotice = null;
    _safeNotify();
  }

  /// Views a reply that is already being generated server-side.
  ///
  /// The endpoint replays whatever has accumulated so far and then streams
  /// live (app.py:4003-4034). If the generation already finished and was
  /// evicted — there is a 20-second grace window (app.py:63) — it emits only
  /// `{end}`, which the normal end handler turns into a refetch. That
  /// degenerate case needs no special handling.
  Future<void> attachToInFlight() async {
    await _closeSession();
    generating = true;
    streamingText = '';
    thinkingText = '';
    _safeNotify();
    try {
      final session =
          await _api.openSse('GET', Endpoints.generationStream(bot.id));
      _consume(session);
    } catch (e) {
      _failTurn(describeNetworkError(e));
    }
  }

  /// Stops generation.
  ///
  /// The SSE stays open on purpose: the cancelled task persists whatever it
  /// produced and then completes, so the attached stream emits `{end}`
  /// naturally and the refetch picks up the partial reply. Tearing the overlay
  /// down here would lose text the server is about to save.
  Future<void> cancel() async {
    if (!generating) return;
    try {
      await _api.cancelGeneration(bot.id);
    } catch (e) {
      error = describeNetworkError(e);
      _safeNotify();
    }
  }

  // --- streaming ------------------------------------------------------------

  void _consume(SseSession session) {
    _session = session;
    _subscription = session.events.listen(
      _onFrame,
      onError: (Object e) => _failTurn(describeNetworkError(e)),
      // A stream that ends without `{end}` — a dropped socket, a killed server
      // — must run the same finalisation, or the UI stays stuck "generating"
      // forever.
      onDone: _finishTurn,
      cancelOnError: false,
    );
  }

  void _onFrame(Map<String, dynamic> json) {
    final frame = StreamFrame.parse(json);
    switch (frame.kind) {
      case FrameKind.chunk:
        // The user's message is definitely persisted by the time tokens flow,
        // so the optimistic bubble can hand over to the refetch.
        streamingText += frame.text ?? '';
        break;
      case FrameKind.thinking:
        thinkingText += frame.text ?? '';
        break;
      case FrameKind.thinkingTruncated:
        thinkingTruncated = true;
        break;
      case FrameKind.error:
        // Surfaced inline and the stream continues; on the persisted path an
        // `{end}` always follows (app.py:4029-4033).
        error = frame.text;
        break;
      case FrameKind.end:
        _finishTurn();
        return;
      case FrameKind.transcript:
      case FrameKind.status:
      case FrameKind.audio:
      case FrameKind.unknown:
        // Not emitted on the text chat stream. Ignored rather than treated as
        // an error, so a future server addition can't break this screen.
        break;
    }
    _safeNotify();
  }

  void _finishTurn() {
    if (_disposed) return;
    generating = false;
    pendingUserText = null;
    pendingImages = const [];
    streamingText = '';
    thinkingText = '';
    thinkingTruncated = false;
    _safeNotify();
    unawaited(_closeSession());
    // The server finished persisting before it said `end`, so its copy is now
    // authoritative.
    unawaited(refetch());
  }

  void _failTurn(String message) {
    if (_disposed) return;
    generating = false;
    pendingUserText = null;
    pendingImages = const [];
    error = message;
    streamingText = '';
    thinkingText = '';
    _safeNotify();
    unawaited(_closeSession());
  }

  Future<void> _closeSession() async {
    final subscription = _subscription;
    final session = _session;
    _subscription = null;
    _session = null;
    await subscription?.cancel();
    await session?.close();
  }

  void clearError() {
    error = null;
    _safeNotify();
  }

  void _safeNotify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_closeSession());
    super.dispose();
  }
}
