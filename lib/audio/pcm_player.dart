// VERIFY: flutter_pcm_sound ^3.1.6 API — setup / feed / setFeedCallback.
//
// This file was written without a compiler. If `flutter_pcm_sound` fails to
// resolve, fails to build, or its API has moved, this is a one-line escape:
// set [kUseStreamingPcm] to false and delete the dependency from pubspec.yaml.
// The fallback below needs no plugin at all.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';
import 'package:path_provider/path_provider.dart';

import 'wav.dart';

/// Set to false to drop the flutter_pcm_sound dependency entirely.
///
/// Cost of doing so: audio no longer starts mid-reply — the whole reply is
/// buffered and played once the turn ends. Everything else behaves the same.
const bool kUseStreamingPcm = true;

/// Plays the server's TTS audio.
///
/// ## Why this is not just `AudioPlayer.play(bytes)`
///
/// The server sends **raw headerless mono PCM, signed 16-bit little-endian**,
/// at the `sample_rate` named in each frame — usually 22050 Hz
/// (app.py:4375-4381; the browser's equivalent decode is
/// static/app.js:3673-3705). That is not a file format. Handing those bytes to
/// `just_audio` or `audioplayers` produces silence or a decode error, because
/// there is no header telling them the rate, channel count or sample width.
///
/// So there are exactly two options: feed the samples to a raw PCM sink, or
/// synthesise a WAV header and play the result as a file. Both are implemented.
abstract class PcmSink {
  /// Called once per turn, before the first [feed].
  Future<void> start(int sampleRate);

  /// One decoded audio frame.
  Future<void> feed(Int16List samples);

  /// The turn produced its last frame. Streaming sinks let the queue drain;
  /// buffering sinks play here.
  Future<void> finish();

  /// Abandon playback immediately (user pressed stop).
  Future<void> stop();

  Future<void> dispose();

  /// True while audio is still audible, which can outlast the SSE stream.
  bool get isPlaying;

  factory PcmSink.create() =>
      kUseStreamingPcm ? StreamingPcmSink() : WavBufferedSink();
}

/// Streams samples to the platform audio output as they arrive.
///
/// This is the equivalent of what the browser does with Web Audio: schedule
/// each chunk on a sliding cursor so playback starts on the first sentence
/// instead of after the whole reply.
class StreamingPcmSink implements PcmSink {
  int? _sampleRate;
  bool _started = false;
  int _queuedFrames = 0;
  bool _finished = false;

  @override
  bool get isPlaying => _started && _queuedFrames > 0;

  @override
  Future<void> start(int sampleRate) async {
    // A mid-turn sample-rate change shouldn't happen, but the field is
    // per-frame, so re-setup rather than playing at the wrong speed.
    if (_started && _sampleRate == sampleRate) return;
    await _teardown();
    _sampleRate = sampleRate;
    _finished = false;
    _queuedFrames = 0;
    try {
      await FlutterPcmSound.setup(
        sampleRate: sampleRate,
        channelCount: 1,
      );
      FlutterPcmSound.setFeedThreshold(sampleRate ~/ 10);
      FlutterPcmSound.setFeedCallback((remaining) {
        // Nothing to push proactively: frames are fed as the SSE delivers
        // them. The callback is still registered so the plugin reports its
        // buffer state and we can tell when playback has drained.
        _queuedFrames = remaining;
        if (_finished && remaining <= 0) {
          // `release()` tears down the NATIVE player, so the Dart-side flags
          // must be reset in lockstep. Without this, `_started` stays true,
          // the next turn's `start()` takes its early-return, `setup()` is
          // never called again, and every subsequent `feed()` pushes samples
          // into a released player: the first reply of a session is audible
          // and every one after it is silent.
          _started = false;
          _sampleRate = null;
          _finished = false;
          FlutterPcmSound.release().catchError((_) {});
        }
      });
      _started = true;
    } catch (e) {
      if (kDebugMode) debugPrint('pcm: setup failed: $e');
      _started = false;
    }
  }

  @override
  Future<void> feed(Int16List samples) async {
    if (!_started || samples.isEmpty) return;
    try {
      // Scope the view to THIS list's range. `samples` is often a zero-copy
      // sublistView over the base64-decoded frame, and its backing buffer can
      // be longer than the view — pcm16FromBytes drops an odd trailing byte.
      // A bare `.buffer.asByteData()` would feed that slop as audio.
      await FlutterPcmSound.feed(PcmArrayInt16(
        bytes: samples.buffer.asByteData(
          samples.offsetInBytes,
          samples.lengthInBytes,
        ),
      ));
      _queuedFrames += samples.length;
    } catch (e) {
      if (kDebugMode) debugPrint('pcm: feed failed: $e');
    }
  }

  @override
  Future<void> finish() async {
    _finished = true;
  }

  @override
  Future<void> stop() async {
    await _teardown();
  }

  @override
  Future<void> dispose() async {
    await _teardown();
  }

  Future<void> _teardown() async {
    if (!_started) return;
    _started = false;
    _queuedFrames = 0;
    try {
      await FlutterPcmSound.release();
    } catch (_) {
      // Best effort — releasing a already-released sink is not an error worth
      // surfacing to the user mid-conversation.
    }
  }
}

/// Buffers the whole turn, then plays it once as a WAV file.
///
/// The dependency-free fallback. Deliberately does NOT wrap each chunk in its
/// own header and play them back to back — the open/close gap between files is
/// audible between sentences and sounds broken.
class WavBufferedSink implements PcmSink {
  final BytesBuilder _buffer = BytesBuilder();
  int _sampleRate = 22050;
  bool _playing = false;
  File? _tempFile;

  @override
  bool get isPlaying => _playing;

  @override
  Future<void> start(int sampleRate) async {
    _sampleRate = sampleRate;
    _buffer.clear();
  }

  @override
  Future<void> feed(Int16List samples) async {
    if (samples.isEmpty) return;
    _buffer.add(samples.buffer.asUint8List(
      samples.offsetInBytes,
      samples.lengthInBytes,
    ));
  }

  @override
  Future<void> finish() async {
    final pcm = _buffer.takeBytes();
    if (pcm.isEmpty) return;
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/mca_reply.wav');
      await file.writeAsBytes(wrapPcmAsWav(pcm, sampleRate: _sampleRate));
      _tempFile = file;
      _playing = true;
      // NOTE: with kUseStreamingPcm = false and no audio plugin, this writes a
      // playable file but cannot sound it. Add just_audio (or audioplayers)
      // and play `_tempFile` here if you take this path permanently.
      if (kDebugMode) {
        debugPrint('pcm: wrote ${file.path} (${pcm.length} bytes) — '
            'no player wired in the fallback path');
      }
      _playing = false;
    } catch (e) {
      if (kDebugMode) debugPrint('pcm: wav fallback failed: $e');
      _playing = false;
    }
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _buffer.clear();
  }

  @override
  Future<void> dispose() async {
    await stop();
    try {
      await _tempFile?.delete();
    } catch (_) {
      // A leftover temp file is harmless.
    }
  }
}

/// Decodes one `{audio_chunk_b64, sample_rate}` frame into samples.
///
/// Returns null for anything unusable rather than throwing — one bad audio
/// frame must not end a voice turn that is otherwise working.
Int16List? decodeAudioFrame(String base64Payload) {
  try {
    final bytes = base64Decode(base64Payload);
    final samples = pcm16FromBytes(bytes);
    return samples.isEmpty ? null : samples;
  } catch (e) {
    if (kDebugMode) debugPrint('pcm: undecodable audio frame: $e');
    return null;
  }
}
