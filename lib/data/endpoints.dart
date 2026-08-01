/// Every server path this app knows about, in one place.
///
/// A "bot" is a row in the server's `conversations` table, so the path segment
/// is `/api/conversations/{id}` even though the UI never says "conversation".
/// Keeping that translation here means the rest of the app can speak in bots.
///
/// Scope note: MiniClosedAI exposes far more than this (backends, evals,
/// knowledge, apps, imports/exports, OpenAI-compatible routes). This app is
/// deliberately bot-interaction-only — if you find yourself adding a path for
/// bot *management*, it belongs in the web UI instead.
library;

class Endpoints {
  const Endpoints._();

  // --- discovery / health ---------------------------------------------------

  /// Cheap reachability probe. Always present, seeded row. (app.py:2092)
  static const String instance = '/api/instance';

  /// Auth-exempt, tiny. Tells us whether a token is expected. (app.py:308)
  static const String authState = '/api/auth/state';

  /// Auth-exempt. `info.title == "MiniClosedAI"` is the definitive fingerprint
  /// (app.py:117), but the payload is large — manual "deep check" only.
  static const String openapi = '/openapi.json';

  /// 404 here is NORMAL and means "no voice backend configured" — hide voice
  /// UI, don't show an error. (app.py:4554, 4584)
  static const String voices = '/api/voices';

  // --- bots -----------------------------------------------------------------

  /// The bot list. (app.py:1818)
  static const String bots = '/api/conversations';

  /// Full bot record including `messages` and `generating`. There is no
  /// separate messages endpoint — history comes from here. (app.py:1849)
  static String bot(int id) => '/api/conversations/$id';

  // --- text chat ------------------------------------------------------------

  /// SSE streaming chat. (app.py:4059)
  static String chatStream(int id) => '/api/conversations/$id/chat/stream';

  /// Non-streaming sibling, same body model. Unused by this app but kept so the
  /// contract is visible in one place. (app.py:3847)
  static String chat(int id) => '/api/conversations/$id/chat';

  /// SSE viewer onto a reply already in flight. Replays the buffer, then
  /// streams live. (app.py:4048)
  static String generationStream(int id) =>
      '/api/conversations/$id/generation/stream';

  /// Stops generation. The partial reply IS persisted. (app.py:4037)
  static String generationCancel(int id) =>
      '/api/conversations/$id/generation/cancel';

  // --- push-to-talk voice ---------------------------------------------------

  /// multipart audio in → SSE (transcript + reply + TTS) out. (app.py:4684)
  static String voiceTurn(int id) => '/api/conversations/$id/voice/turn';

  /// Same stream, but the client supplies the transcript. (app.py:4801)
  static String voiceSay(int id) => '/api/conversations/$id/voice/say';

  // --- live call ------------------------------------------------------------

  /// Body is `{voice, language}` and NOTHING else — extra="forbid".
  /// (app.py:4936-4942)
  static String callConfigure(int id) =>
      '/api/conversations/$id/call/configure';

  /// Body is `{sdp, type, webrtc_id}`; returns the SDP answer.
  /// This model is extra="allow", unlike every other one. (app.py:4945-4950)
  static String callOffer(int id) => '/api/conversations/$id/call/offer';

  /// SSE event stream for a call. `webrtcId` is CLIENT-generated and must match
  /// the one sent in the offer. (app.py:5218)
  static String callEvents(int id, String webrtcId) =>
      '/api/conversations/$id/call/events/$webrtcId';
}
