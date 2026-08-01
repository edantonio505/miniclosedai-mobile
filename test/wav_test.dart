import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:miniclosedai_mobile/audio/wav.dart';

/// The server's TTS audio is headerless PCM, so these 44 bytes are the only
/// thing standing between the bot's voice and silence. Every offset is checked
/// explicitly because a single wrong one produces static rather than an error.
void main() {
  String tag(Uint8List h, int offset) =>
      ascii.decode(h.sublist(offset, offset + 4));

  group('wavHeader', () {
    final header = wavHeader(sampleRate: 22050, dataLength: 1000);

    test('is exactly 44 bytes', () {
      expect(header.length, 44);
    });

    test('has the right chunk tags', () {
      expect(tag(header, 0), 'RIFF');
      expect(tag(header, 8), 'WAVE');
      expect(tag(header, 12), 'fmt ');
      expect(tag(header, 36), 'data');
    });

    test('declares uncompressed mono PCM16', () {
      final v = ByteData.sublistView(header);
      expect(v.getUint32(16, Endian.little), 16, reason: 'fmt chunk size');
      expect(v.getUint16(20, Endian.little), 1, reason: 'PCM format tag');
      expect(v.getUint16(22, Endian.little), 1, reason: 'mono');
      expect(v.getUint16(34, Endian.little), 16, reason: 'bits per sample');
    });

    test('computes derived rate fields', () {
      final v = ByteData.sublistView(header);
      expect(v.getUint32(24, Endian.little), 22050, reason: 'sample rate');
      // 22050 Hz * 1 channel * 2 bytes
      expect(v.getUint32(28, Endian.little), 44100, reason: 'byte rate');
      expect(v.getUint16(32, Endian.little), 2, reason: 'block align');
    });

    test('sizes reference the payload', () {
      final v = ByteData.sublistView(header);
      expect(v.getUint32(4, Endian.little), 1036, reason: '36 + dataLength');
      expect(v.getUint32(40, Endian.little), 1000, reason: 'dataLength');
    });

    test('handles the default 22050 and a zero-length payload', () {
      final empty = wavHeader(sampleRate: 22050, dataLength: 0);
      final v = ByteData.sublistView(empty);
      expect(v.getUint32(4, Endian.little), 36);
      expect(v.getUint32(40, Endian.little), 0);
    });

    test('honours a non-default sample rate', () {
      final v = ByteData.sublistView(wavHeader(sampleRate: 24000, dataLength: 8));
      expect(v.getUint32(24, Endian.little), 24000);
      expect(v.getUint32(28, Endian.little), 48000);
    });
  });

  group('wrapPcmAsWav', () {
    test('prepends the header and preserves the payload', () {
      final pcm = Uint8List.fromList([1, 2, 3, 4, 5, 6]);
      final wav = wrapPcmAsWav(pcm, sampleRate: 22050);
      expect(wav.length, 44 + 6);
      expect(tag(wav, 0), 'RIFF');
      expect(wav.sublist(44), pcm);
      expect(ByteData.sublistView(wav).getUint32(40, Endian.little), 6);
    });
  });

  group('pcm16FromBytes', () {
    test('decodes little-endian signed samples', () {
      // 0x0100 = 256, 0xFFFF = -1, 0x8000 = -32768, 0x7FFF = 32767
      final bytes = Uint8List.fromList([
        0x00, 0x01, //
        0xFF, 0xFF, //
        0x00, 0x80, //
        0xFF, 0x7F, //
      ]);
      final samples = pcm16FromBytes(bytes);
      expect(samples.length, 4);
      expect(samples[0], 256);
      expect(samples[1], -1);
      expect(samples[2], -32768);
      expect(samples[3], 32767);
    });

    test('produces one sample per two bytes, not per byte', () {
      // Guards the sublistView range-units trap: its start/end are indices into
      // the SOURCE bytes, so passing a sample count would halve the audio.
      final bytes = Uint8List(200);
      expect(pcm16FromBytes(bytes).length, 100);
    });

    test('drops a stray odd trailing byte', () {
      final bytes = Uint8List.fromList([0x00, 0x01, 0x7F]);
      final samples = pcm16FromBytes(bytes);
      expect(samples.length, 1);
      expect(samples[0], 256);
    });

    test('handles an empty buffer', () {
      expect(pcm16FromBytes(Uint8List(0)).length, 0);
      expect(pcm16FromBytes(Uint8List.fromList([0x01])).length, 0);
    });

    test('decodes a base64 chunk the way the server sends it', () {
      // A real frame is {"audio_chunk_b64": "...", "sample_rate": 22050}.
      final samples = pcm16FromBytes(base64Decode('AAECAw=='));
      expect(samples.length, 2);
      expect(samples[0], 0x0100);
      expect(samples[1], 0x0302);
    });

    test('an unaligned view still decodes correctly', () {
      // sublistView throws on a misaligned offset, so the fallback path must
      // handle it rather than crashing mid-playback.
      final backing = Uint8List.fromList([0xAA, 0x00, 0x01, 0xFF, 0xFF]);
      final offset = Uint8List.sublistView(backing, 1);
      final samples = pcm16FromBytes(offset);
      expect(samples.length, 2);
      expect(samples[0], 256);
      expect(samples[1], -1);
    });
  });
}
