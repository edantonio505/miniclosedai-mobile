// VERIFY: speech_to_text ^7.0.0 API — SpeechToText(), initialize(), listen(),
// stop(), SpeechRecognitionResult, SpeechListenOptions.
//
// The 6.x and 7.x APIs agree on everything this file uses; 7.x moved the
// `listen` tuning arguments into a `SpeechListenOptions` object, which is the
// one spot likely to need adjusting if you pin 6.6.2 instead. In 6.x the call
// is `listen(onResult: ..., listenMode: ListenMode.dictation, partialResults: true)`.

import 'dart:async';

import 'package:flutter/foundation.dart';
// `speech_to_text.dart` imports SpeechRecognitionResult but does not re-export
// it, so the onResult callback's parameter type needs its own import.
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Set false to disable on-device transcription entirely and always send audio
/// to the server (the app's original behaviour). Also the escape hatch if
/// `speech_to_text` won't resolve for your Dart version.
const bool kUseDeviceAsr = true;

/// On-device speech recognition, used to skip the server's ASR.
///
/// ## Why this exists
///
/// MiniClosedAI offers two push-to-talk endpoints:
///
///   * `/voice/turn` — upload audio, the voice backend runs Whisper. One
///     request, but it depends on the backend's ASR being healthy.
///   * `/voice/say`  — send text you already have; the server skips Whisper
///     and goes straight to the bot and TTS.
///
/// The web UI prefers the second whenever the browser can transcribe locally
/// (`static/app.js:3908-3911`), falling back to the first otherwise. This app
/// now does the same, for the same reason: it removes a hard dependency on a
/// remote ASR service that can be down while everything else about the voice
/// backend — including its voices — works fine.
///
/// It is a genuine improvement even with a healthy backend: no audio upload, so
/// the reply starts sooner, and it works on a slow connection.
///
/// **Transcription quality differs.** The phone's recognizer is not Whisper.
/// When the server's ASR is available, [DeviceSpeech] is still preferred for
/// latency, but the server path remains the automatic fallback whenever the
/// device produces nothing.
class DeviceSpeech {
  final SpeechToText _speech = SpeechToText();

  bool _available = false;
  bool _initialized = false;
  bool _listening = false;

  /// Latest transcript, updated live while listening.
  String transcript = '';

  /// True when the platform has a usable recognizer AND permission.
  bool get isAvailable => kUseDeviceAsr && _available;
  bool get isListening => _listening;

  /// Called on every partial result so the UI can show words as they land.
  void Function(String partial)? onPartial;

  /// Safe to call repeatedly; only the first call does work.
  ///
  /// Returns false when the device has no recognizer, the user denied the
  /// permission, or the plugin failed to start — every one of which is a
  /// normal condition that must fall back rather than error.
  Future<bool> init() async {
    if (!kUseDeviceAsr) return false;
    if (_initialized) return _available;
    _initialized = true;
    try {
      _available = await _speech.initialize(
        onError: (error) {
          // `error_no_match` and `error_speech_timeout` are routine — the user
          // said nothing, or paused. Not worth surfacing.
          if (kDebugMode) debugPrint('device asr: ${error.errorMsg}');
        },
        onStatus: (status) {
          if (status == 'done' || status == 'notListening') _listening = false;
        },
      );
    } catch (e) {
      if (kDebugMode) debugPrint('device asr: initialize failed: $e');
      _available = false;
    }
    return _available;
  }

  /// Begins listening. Returns false if unavailable — the caller then relies on
  /// the recorded audio and the server's ASR.
  Future<bool> start({String localeId = 'en_US'}) async {
    if (!await init()) return false;
    transcript = '';
    try {
      await _speech.listen(
        onResult: (SpeechRecognitionResult result) {
          transcript = result.recognizedWords;
          onPartial?.call(transcript);
        },
        localeId: localeId,
        listenOptions: SpeechListenOptions(
          // Dictation keeps the recognizer running through short pauses instead
          // of finalising on the first gap — the user is holding a button and
          // decides when they're done, not the recognizer.
          listenMode: ListenMode.dictation,
          partialResults: true,
          cancelOnError: false,
        ),
        // Generous ceilings: the button, not the timer, ends the turn.
        listenFor: const Duration(minutes: 2),
        pauseFor: const Duration(seconds: 30),
      );
      _listening = true;
      return true;
    } catch (e) {
      if (kDebugMode) debugPrint('device asr: listen failed: $e');
      _listening = false;
      return false;
    }
  }

  /// Stops and returns the final transcript, or null if nothing was heard.
  Future<String?> stop() async {
    if (!_listening) return _clean(transcript);
    _listening = false;
    try {
      await _speech.stop();
    } catch (e) {
      if (kDebugMode) debugPrint('device asr: stop failed: $e');
    }
    // The last partial often arrives fractionally after stop() returns.
    await Future<void>.delayed(const Duration(milliseconds: 220));
    return _clean(transcript);
  }

  Future<void> cancel() async {
    _listening = false;
    transcript = '';
    try {
      await _speech.cancel();
    } catch (_) {
      // Cancelling an idle recognizer is not an error.
    }
  }

  static String? _clean(String raw) {
    final text = raw.trim();
    return text.isEmpty ? null : text;
  }
}
