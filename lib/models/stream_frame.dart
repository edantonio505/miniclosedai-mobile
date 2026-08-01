/// A typed view over one decoded SSE frame.
///
/// All three of the server's streaming subsystems — chat, push-to-talk voice
/// and live call — emit unnamed `data: <json>` frames with no `event:` line,
/// and their payload shapes overlap heavily. Rather than three near-identical
/// switch statements, every consumer decodes into this one type.
///
/// Frame shapes by producer:
///
///   /chat/stream            (app.py:4001-4034, 4118-4180)
///     {chunk} {thinking} {thinking_truncated[,reason,limit]} {error}
///     {end, truncated}
///
///   /voice/turn, /voice/say (app.py:4710-4795)
///     {transcript, asr_language|asr_source} {status} {chunk}
///     {audio_chunk_b64, sample_rate} {error} {end}
///
///   /call/events/{id}       (app.py:5240)
///     {status} {transcript} {chunk} {error} {end}
///
/// Note the asymmetry the [truncated] field documents: chat's `{end}` carries
/// `truncated`, voice's does not. It is nullable for that reason, not by
/// accident.
library;

enum FrameKind {
  /// A token (or, for MCP/tool bots, the entire reply at once).
  chunk,

  /// Reasoning tokens. Never persisted — they vanish on the post-`end` refetch,
  /// which is correct behaviour, not a bug.
  thinking,

  /// Reasoning was cut short by max_thinking_tokens.
  thinkingTruncated,

  /// ASR result (voice) or the user's line (call).
  transcript,

  /// A phase label: searching_knowledge, thinking, listening, speaking, …
  status,

  /// Base64 raw PCM. See lib/audio/pcm_player.dart — this is NOT a playable
  /// audio file.
  audio,

  /// Recoverable on every stream we consume. On voice and call streams an
  /// error is explicitly NOT terminal — the browser logs it and keeps the call
  /// up (static/app.js:4336-4340).
  error,

  /// Terminal.
  end,

  /// Anything the server adds later. Ignored rather than crashed on.
  unknown,
}

class StreamFrame {
  const StreamFrame._(this.kind, this.raw, {this.text, this.intValue});

  final FrameKind kind;
  final Map<String, dynamic> raw;

  /// The frame's payload text: the token, the transcript, the status label, the
  /// error message, or the base64 audio blob, depending on [kind].
  final String? text;

  /// `sample_rate` for audio frames; `limit` for thinkingTruncated frames.
  final int? intValue;

  /// Order matters. `end` is checked first so a frame carrying both `error` and
  /// `end` still terminates. `transcript` precedes `chunk` because the voice
  /// stream's opening frame has a transcript and nothing else.
  static StreamFrame parse(Map<String, dynamic> j) {
    if (j['end'] == true) {
      return StreamFrame._(FrameKind.end, j);
    }
    final error = j['error'];
    if (error != null) {
      return StreamFrame._(FrameKind.error, j, text: _str(error));
    }
    final audio = j['audio_chunk_b64'];
    if (audio is String && audio.isNotEmpty) {
      return StreamFrame._(
        FrameKind.audio,
        j,
        text: audio,
        intValue: (j['sample_rate'] as num?)?.toInt(),
      );
    }
    if (j.containsKey('transcript')) {
      return StreamFrame._(FrameKind.transcript, j,
          text: _str(j['transcript']));
    }
    final status = j['status'];
    if (status is String) {
      return StreamFrame._(FrameKind.status, j, text: status);
    }
    if (j['thinking_truncated'] == true) {
      return StreamFrame._(
        FrameKind.thinkingTruncated,
        j,
        // Present only on the direct (non-persist) path — null on the
        // resilient path, which is why the UI must not print it unguarded.
        intValue: (j['limit'] as num?)?.toInt(),
      );
    }
    final thinking = j['thinking'];
    if (thinking is String) {
      return StreamFrame._(FrameKind.thinking, j, text: thinking);
    }
    final chunk = j['chunk'];
    if (chunk is String) {
      return StreamFrame._(FrameKind.chunk, j, text: chunk);
    }
    return StreamFrame._(FrameKind.unknown, j);
  }

  /// Chat's `{end}` carries this; voice's does not. Null means "not reported".
  bool? get truncated {
    final t = raw['truncated'];
    return t is bool ? t : null;
  }

  /// Voice frames tag where the transcript came from: `asr_language` when the
  /// server ran Whisper, `asr_source: "browser"` when the client supplied it.
  String? get asrLanguage => raw['asr_language'] as String?;

  static String _str(Object? v) => v is String ? v : v.toString();

  @override
  String toString() => 'StreamFrame(${kind.name}, ${text ?? ''})';
}

/// Server-emitted phase labels, mapped for display.
///
/// The server only ever emits `searching_knowledge` and `thinking` on the voice
/// stream (app.py:4746, 4751, 4844, 4847); the call stream adds `connecting`,
/// `listening`, `transcribing` and `speaking` (static/app.js:4315-4321).
String statusLabel(String? status) {
  switch (status) {
    case 'searching_knowledge':
      return 'Searching knowledge…';
    case 'thinking':
      return 'Thinking…';
    case 'transcribing':
      return 'Transcribing…';
    case 'listening':
      return 'Listening';
    case 'speaking':
      return 'Speaking…';
    case 'connecting':
      return 'Connecting…';
    case null:
    case '':
      return '';
    default:
      return status!;
  }
}
