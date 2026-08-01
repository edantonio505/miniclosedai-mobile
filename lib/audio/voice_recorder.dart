// VERIFY: record ^5.1.2 API — AudioRecorder(), RecordConfig, AudioEncoder.wav.
//
// v5 renamed `Record()` to `AudioRecorder()` and moved the encoder/rate
// arguments into a `RecordConfig` object. If this file fights the analyzer,
// that migration is almost certainly why — the shape of everything else here
// is independent of the plugin.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// Push-to-talk capture.
///
/// Records to a WAV file on disk rather than streaming: the server wants one
/// complete multipart upload (app.py:4684), so there is nothing to gain from
/// streaming capture, and a file keeps the recorded turn intact if the upload
/// needs a retry.
///
/// WAV specifically, not the browser's webm/ogg. The server accepts several
/// container formats and decodes them with PyAV (app.py:4706-4707), but WAV
/// removes any question about which codecs are present on a given device.
class VoiceRecorder {
  final AudioRecorder _recorder = AudioRecorder();

  String? _path;
  bool _recording = false;

  bool get isRecording => _recording;

  /// True when the OS has granted microphone access.
  Future<bool> hasPermission() async {
    try {
      return await _recorder.hasPermission();
    } catch (e) {
      if (kDebugMode) debugPrint('recorder: permission check failed: $e');
      return false;
    }
  }

  /// Begins capture. Returns false if permission was denied or the platform
  /// refused to start.
  Future<bool> start() async {
    if (_recording) return true;
    if (!await hasPermission()) return false;

    try {
      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/mca_turn_${DateTime.now().millisecondsSinceEpoch}.wav';
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          // 16 kHz mono is what speech recognition wants; higher rates just
          // make the upload bigger without helping the transcript.
          sampleRate: 16000,
          numChannels: 1,
        ),
        path: path,
      );
      _path = path;
      _recording = true;
      return true;
    } catch (e) {
      if (kDebugMode) debugPrint('recorder: start failed: $e');
      _recording = false;
      return false;
    }
  }

  /// Stops capture and returns the recorded bytes, or null if nothing usable
  /// was captured.
  Future<Uint8List?> stop() async {
    if (!_recording) return null;
    _recording = false;
    try {
      final path = await _recorder.stop() ?? _path;
      if (path == null) return null;
      final file = File(path);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      // Delete eagerly — these accumulate fast on a chatty device.
      unawaited(file.delete());
      // A 44-byte file is a header with no audio: the user tapped rather than
      // held. Treat as nothing said.
      return bytes.length > 44 ? bytes : null;
    } catch (e) {
      if (kDebugMode) debugPrint('recorder: stop failed: $e');
      return null;
    } finally {
      _path = null;
    }
  }

  /// Stops and discards — the user slid to cancel.
  Future<void> cancel() async {
    if (!_recording) return;
    _recording = false;
    try {
      final path = await _recorder.stop() ?? _path;
      if (path != null) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
    } catch (e) {
      if (kDebugMode) debugPrint('recorder: cancel failed: $e');
    } finally {
      _path = null;
    }
  }

  Future<void> dispose() async {
    try {
      if (_recording) await cancel();
      await _recorder.dispose();
    } catch (_) {
      // Disposing an already-disposed recorder is not worth surfacing.
    }
  }
}
