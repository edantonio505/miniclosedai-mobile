import 'dart:async';

import 'package:flutter/foundation.dart';

import '../audio/device_speech.dart';
import '../audio/pcm_player.dart';
import '../audio/voice_recorder.dart';
import '../data/api_client.dart';
import '../data/endpoints.dart';
import '../models/models.dart' show OutgoingAttachment;
import '../models/stream_frame.dart' show FrameKind, StreamFrame, statusLabel;
import 'chat_state.dart';

enum VoicePhase {
  idle,
  recording,
  uploading,
  transcribing,
  thinking,
  speaking,
}

/// One push-to-talk exchange: record, upload, and play the reply.
///
/// Split out of [ChatState] purely for size — it writes its results into the
/// same conversation, and both are created and disposed by ChatScreen.
///
/// The server does all the work in a single request: `/voice/turn` takes the
/// audio, runs ASR, runs the bot, runs TTS, persists the turn, and narrates the
/// whole thing back over one SSE stream (app.py:4684-4795). So there is no
/// orchestration here — just decode the frames and put them somewhere.
class VoiceTurnState extends ChangeNotifier {
  VoiceTurnState({required ChatState chat, required ApiClient api})
      : _chat = chat,
        _api = api;

  final ChatState _chat;
  final ApiClient _api;

  final VoiceRecorder _recorder = VoiceRecorder();
  final DeviceSpeech _deviceSpeech = DeviceSpeech();

  /// Which capture path this turn took. The microphone only supports one, so
  /// this decides which of the two to stop and which endpoint to send to.
  bool _usingDeviceAsr = false;
  PcmSink? _sink;

  /// Live on-device transcript, shown while the user is still holding the mic.
  /// The server's echoed transcript replaces it once the turn is sent.
  String? livePartial;

  VoicePhase phase = VoicePhase.idle;
  String? error;

  /// The ASR result, shown as soon as the server reports it.
  String? transcript;

  /// The reply text as it streams, mirrored into the chat transcript.
  String replyText = '';

  /// The server's own phase word, when it sent one. Preferred over our local
  /// [phase] for display because it distinguishes states we don't model —
  /// "searching knowledge" versus plain "thinking", for instance.
  String? serverStatus;

  Duration elapsed = Duration.zero;
  Timer? _timer;

  SseSession? _session;
  StreamSubscription<Map<String, dynamic>>? _subscription;

  bool _disposed = false;

  /// Polls the sink while a reply is still audible.
  ///
  /// Needed because playback OUTLIVES the phase: the server emits `{end}` once
  /// it has sent the last audio chunk, but the sink is still draining several
  /// seconds of buffered speech at that point. Nothing else would notify the UI
  /// when that finally stops.
  Timer? _playbackWatch;

  /// Set when the user silences a reply, cleared when the next turn starts.
  ///
  /// Stopping the sink alone is not enough: audio frames keep arriving on the
  /// SSE stream afterwards and [_playAudio] would re-`setup` the sink on the
  /// very next one, so the reply would simply resume a moment later.
  bool _playbackSilenced = false;

  bool get isBusy => phase != VoicePhase.idle;

  /// True while the bot's reply is still coming out of the speaker — including
  /// after the turn itself has finished. This is what a "stop talking" control
  /// keys off, not [isBusy].
  bool get isSpeaking => _sink?.isPlaying ?? false;

  String get statusText {
    // While the server is narrating, use its words rather than our guess.
    if (phase == VoicePhase.thinking && serverStatus != null) {
      final label = statusLabel(serverStatus);
      if (label.isNotEmpty) return label;
    }
    switch (phase) {
      case VoicePhase.idle:
        return '';
      case VoicePhase.recording:
        return 'Recording…';
      case VoicePhase.uploading:
        return 'Sending…';
      case VoicePhase.transcribing:
        return 'Transcribing…';
      case VoicePhase.thinking:
        return 'Thinking…';
      case VoicePhase.speaking:
        return 'Speaking…';
    }
  }

  // --- recording ------------------------------------------------------------

  Future<void> startRecording() async {
    if (isBusy || _chat.busy) return;
    error = null;
    transcript = null;
    replyText = '';
    serverStatus = null;
    livePartial = null;
    // Silencing applies to one reply, not to the session.
    _playbackSilenced = false;

    // These two CANNOT run at once. Android grants the microphone to a single
    // capture client: `record` opens `rec-main-mic` and SpeechRecognizer is then
    // starved, finishes with NO_SPEECH_DETECTED, and every turn silently falls
    // back to the server's ASR — which is the whole thing on-device recognition
    // exists to avoid. So it's one or the other, recognizer first.
    _deviceSpeech.onPartial = (partial) {
      livePartial = partial;
      _notify();
    };
    _usingDeviceAsr = await _deviceSpeech.start();

    if (!_usingDeviceAsr) {
      // No recognizer on this device (or it refused to start): capture audio
      // and let the server transcribe, exactly as before.
      final started = await _recorder.start();
      if (!started) {
        error = 'Microphone permission is required to talk to this bot.';
        _notify();
        return;
      }
    }

    phase = VoicePhase.recording;
    elapsed = Duration.zero;
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      elapsed += const Duration(seconds: 1);
      _notify();
    });
    _notify();
  }

  Future<void> cancelRecording() async {
    _timer?.cancel();
    _timer = null;
    await _recorder.cancel();
    await _deviceSpeech.cancel();
    phase = VoicePhase.idle;
    elapsed = Duration.zero;
    livePartial = null;
    _notify();
  }

  /// Ends the recording and sends it.
  ///
  /// With [attachments], the turn takes a different route entirely — see
  /// [_sendWithAttachments]. Returns true when those attachments were actually
  /// consumed, so the composer only clears its preview strip on a turn that
  /// really went out.
  Future<bool> stopAndSend({
    List<OutgoingAttachment> attachments = const [],
  }) async {
    if (phase != VoicePhase.recording) return false;
    _timer?.cancel();
    _timer = null;

    // Only one of these was ever started — see startRecording.
    final audio = _usingDeviceAsr ? null : await _recorder.stop();
    final spoken = _usingDeviceAsr ? await _deviceSpeech.stop() : null;
    elapsed = Duration.zero;
    livePartial = null;

    if ((audio == null || audio.isEmpty) && spoken == null) {
      // Tapped instead of held, or nothing was heard. With on-device ASR there
      // is deliberately no recorded audio to fall back on, so say so rather
      // than ending the turn silently — the user needs to know to speak again.
      if (_usingDeviceAsr) {
        error = "Didn't catch that — hold the button and speak again.";
      }
      phase = VoicePhase.idle;
      _notify();
      return false;
    }

    phase = VoicePhase.uploading;
    _notify();

    // A picture changes where the turn goes. The voice endpoints cannot carry
    // one — VoiceSayRequest is extra="forbid" over {text, voice, language},
    // and /voice/turn's form takes only audio and language — so the image
    // would have to be dropped to keep using them.
    if (attachments.isNotEmpty) {
      return _sendWithAttachments(
        attachments: attachments,
        spoken: spoken,
        audio: audio,
      );
    }

    // Prefer the text path. This is the same preference the web UI applies
    // (static/app.js:3908-3911) and it matters for more than latency: it means
    // push-to-talk keeps working when the voice backend's own speech
    // recognition is unavailable, which is a real and recurring failure mode
    // for a hosted backend. The bot's voice still comes from that backend, so
    // nothing about the reply changes.
    try {
      if (spoken != null) {
        transcript = spoken;
        final session = await _api.openSse(
          'POST',
          Endpoints.voiceSay(_chat.bot.id),
          // VoiceSayRequest is extra="forbid" (app.py:4255-4264) and takes
          // text / voice / language. Voice and language are omitted so the
          // server applies whatever the Bots page saved.
          body: {'text': spoken},
        );
        phase = VoicePhase.thinking;
        _notify();
        _consume(session);
        return false;
      }

      if (audio == null || audio.isEmpty) {
        phase = VoicePhase.idle;
        _notify();
        return false;
      }

      final session = await _api.openMultipartSse(
        Endpoints.voiceTurn(_chat.bot.id),
        audioBytes: audio,
        filename: 'voice.wav',
        contentType: 'audio/wav',
        // Language is omitted so the server resolves the bot's own setting
        // (app.py:4687) rather than us guessing.
      );
      phase = VoicePhase.transcribing;
      _notify();
      _consume(session);
    } catch (e) {
      _fail(describeNetworkError(e));
    }
    return false;
  }

  /// A spoken turn that also carries a picture.
  ///
  /// Speech is turned into text **first**, and then the text and the image go
  /// to the bot's model as a single `/chat/stream` request. The picture never
  /// touches the voice backend: that service does ASR and TTS, it does not run
  /// the model, and its request bodies have nowhere to put an attachment.
  ///
  /// Transcription reuses whichever path recorded the audio — the on-device
  /// recognizer when it was available, `/voice/transcribe` otherwise — so this
  /// keeps working when the backend's Whisper is down, exactly like the normal
  /// push-to-talk path does.
  ///
  /// Once there is a transcript, the turn is handed to [ChatState]: it already
  /// owns persistence, history, the streaming overlay, the 409 conflict path
  /// and the post-`end` refetch. Duplicating any of that here is how the two
  /// diverge.
  ///
  /// The reply comes back as text rather than speech. Nothing is lost that
  /// could have been kept — a spoken reply would mean sending the turn to the
  /// voice backend, which is precisely what cannot carry the image.
  Future<bool> _sendWithAttachments({
    required List<OutgoingAttachment> attachments,
    required String? spoken,
    required List<int>? audio,
  }) async {
    try {
      var text = spoken?.trim() ?? '';

      if (text.isEmpty && audio != null && audio.isNotEmpty) {
        phase = VoicePhase.transcribing;
        _notify();
        text = (await _api.transcribeAudio(_chat.bot.id, audioBytes: audio))
                ?.trim() ??
            '';
      }

      if (text.isEmpty) {
        // Silence and a failed recognizer look identical from here, and
        // sending the picture with no words would ask the bot a question the
        // user never asked. Keep the image staged so they can just speak again.
        error = "Didn't catch that — hold the button and speak again.";
        phase = VoicePhase.idle;
        _notify();
        return false;
      }

      transcript = null;
      replyText = '';
      phase = VoicePhase.idle;
      _notify();

      await _chat.send(text, attachments: attachments);
      return true;
    } catch (e) {
      _fail(describeNetworkError(e));
      return false;
    }
  }

  // --- streaming ------------------------------------------------------------

  void _consume(SseSession session) {
    _session = session;
    _subscription = session.events.listen(
      _onFrame,
      onError: (Object e) => _fail(describeNetworkError(e)),
      onDone: _finish,
      cancelOnError: false,
    );
  }

  Future<void> _onFrame(Map<String, dynamic> json) async {
    final frame = StreamFrame.parse(json);
    switch (frame.kind) {
      case FrameKind.transcript:
        // Authoritative — replaces anything shown optimistically. An empty
        // transcript means the server heard nothing (app.py:4721) and an
        // `{end}` follows immediately.
        transcript = frame.text;
        phase = VoicePhase.thinking;
        break;

      case FrameKind.status:
        // Only `searching_knowledge` and `thinking` appear on this stream
        // (app.py:4746, 4751). Both mean "working on it" as far as our own
        // phase machine cares; the distinction is kept for the label.
        serverStatus = frame.text;
        phase = VoicePhase.thinking;
        break;

      case FrameKind.chunk:
        replyText += frame.text ?? '';
        break;

      case FrameKind.audio:
        phase = VoicePhase.speaking;
        await _playAudio(frame);
        break;

      case FrameKind.error:
        // Non-terminal by design — a TTS hiccup shouldn't discard a reply that
        // already arrived as text. An `{end}` still follows.
        //
        // Note this arrives on a 200 response: the SSE has already started, so
        // an upstream 502 reaches us as frame text rather than an HTTP status.
        error = describeVoiceError(frame.text);
        break;

      case FrameKind.end:
        _finish();
        return;

      case FrameKind.thinking:
      case FrameKind.thinkingTruncated:
      case FrameKind.unknown:
        break;
    }
    _notify();
  }

  Future<void> _playAudio(StreamFrame frame) async {
    // The user silenced this reply; drop the remaining chunks on the floor
    // rather than letting them restart the sink.
    if (_playbackSilenced) return;
    final payload = frame.text;
    if (payload == null || payload.isEmpty) return;

    final samples = decodeAudioFrame(payload);
    if (samples == null) return;

    // The rate is per-frame; the browser defaults to 22050 when it's absent
    // (static/app.js:3673-3705).
    final sampleRate = frame.intValue ?? 22050;

    _sink ??= PcmSink.create();
    await _sink!.start(sampleRate);
    await _sink!.feed(samples);
  }

  void _finish() {
    if (_disposed) return;
    phase = VoicePhase.idle;
    transcript = null;
    replyText = '';
    serverStatus = null;
    _notify();

    unawaited(_sink?.finish());
    unawaited(_closeSession());
    // The server persisted both sides of the turn before emitting `end`
    // (app.py:4788-4795), so its copy is authoritative.
    unawaited(_chat.refetch());
    // Audio keeps playing past this point; follow it so the stop control
    // disappears exactly when the speaker goes quiet.
    _watchPlayback();
  }

  void _watchPlayback() {
    _playbackWatch?.cancel();
    _playbackWatch = null;
    if (!isSpeaking) return;
    _notify();
    _playbackWatch = Timer.periodic(const Duration(milliseconds: 400), (timer) {
      if (_disposed || !isSpeaking) {
        timer.cancel();
        _playbackWatch = null;
        _notify();
      }
    });
  }

  /// Silences the reply without touching the conversation.
  ///
  /// Deliberately narrower than [stopEverything]: the turn is already persisted
  /// server-side by the time audio plays, so this only cuts the speaker. The
  /// text of the reply stays on screen.
  Future<void> stopPlayback() async {
    _playbackSilenced = true;
    _playbackWatch?.cancel();
    _playbackWatch = null;
    await _sink?.stop();
    _notify();
  }

  void _fail(String message) {
    if (_disposed) return;
    phase = VoicePhase.idle;
    error = message;
    elapsed = Duration.zero;
    _notify();
    unawaited(_closeSession());
  }

  /// Aborts a turn in progress: stops the upload stream and silences playback.
  Future<void> stopEverything() async {
    _timer?.cancel();
    _timer = null;
    _playbackWatch?.cancel();
    _playbackWatch = null;
    await _recorder.cancel();
    await _deviceSpeech.cancel();
    livePartial = null;
    await _closeSession();
    await _sink?.stop();
    phase = VoicePhase.idle;
    elapsed = Duration.zero;
    _notify();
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
    _notify();
  }

  void _notify() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _playbackWatch?.cancel();
    unawaited(_closeSession());
    unawaited(_recorder.dispose());
    unawaited(_deviceSpeech.cancel());
    unawaited(_sink?.dispose());
    super.dispose();
  }
}
