import 'dart:typed_data';

/// Builds a 44-byte canonical WAV header for raw PCM.
///
/// The server's TTS audio arrives as headerless PCM (see pcm_player.dart), and
/// no ordinary audio player will touch it without this in front. Pure function,
/// no I/O, byte-for-byte unit-tested — the field offsets are exactly the ones
/// every WAV parser expects and a single wrong offset produces silence or
/// static rather than an error.
///
///   offset  size  field
///   0       4     "RIFF"
///   4       4     file size - 8
///   8       4     "WAVE"
///   12      4     "fmt "
///   16      4     16            (PCM fmt chunk size)
///   20      2     1             (PCM, uncompressed)
///   22      2     channels
///   24      4     sample rate
///   28      4     byte rate     = rate * channels * bytesPerSample
///   32      2     block align   = channels * bytesPerSample
///   34      2     bits per sample
///   36      4     "data"
///   40      4     data size
Uint8List wavHeader({
  required int sampleRate,
  required int dataLength,
  int channels = 1,
  int bitsPerSample = 16,
}) {
  final bytesPerSample = bitsPerSample ~/ 8;
  final byteRate = sampleRate * channels * bytesPerSample;
  final blockAlign = channels * bytesPerSample;

  final header = ByteData(44);

  void ascii(int offset, String tag) {
    for (var i = 0; i < tag.length; i++) {
      header.setUint8(offset + i, tag.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  header.setUint32(4, 36 + dataLength, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little); // PCM
  header.setUint16(22, channels, Endian.little);
  header.setUint32(24, sampleRate, Endian.little);
  header.setUint32(28, byteRate, Endian.little);
  header.setUint16(32, blockAlign, Endian.little);
  header.setUint16(34, bitsPerSample, Endian.little);
  ascii(36, 'data');
  header.setUint32(40, dataLength, Endian.little);

  return header.buffer.asUint8List();
}

/// Header + PCM payload, ready to write to a file and play.
Uint8List wrapPcmAsWav(Uint8List pcm, {required int sampleRate}) {
  final header = wavHeader(sampleRate: sampleRate, dataLength: pcm.lengthInBytes);
  final out = Uint8List(header.length + pcm.lengthInBytes);
  out.setRange(0, header.length, header);
  out.setRange(header.length, out.length, pcm);
  return out;
}

/// Reinterprets the server's raw bytes as signed 16-bit little-endian samples.
///
/// The server sends mono PCM16LE (app.py:4375-4381; the browser's equivalent
/// decode is static/app.js:3673-3705). On every device this app targets the
/// host is little-endian, so the common path is a zero-copy view; the explicit
/// path exists so a big-endian host would produce correct audio instead of
/// noise.
Int16List pcm16FromBytes(Uint8List bytes) {
  // An odd trailing byte means a sample was split across chunk boundaries;
  // dropping it costs 1/22050th of a second and avoids reading past the end.
  final usable = bytes.lengthInBytes & ~1;
  if (usable == 0) return Int16List(0);

  // NOTE: sublistView's start/end are indices into the SOURCE list's elements
  // — bytes, here — not into the Int16List being created. Passing a sample
  // count would silently halve the audio.
  //
  // It also requires the view to be 2-byte aligned; a base64-decoded Uint8List
  // starts at offset 0, but a sublist passed in from elsewhere might not.
  if (Endian.host == Endian.little && bytes.offsetInBytes.isEven) {
    return Int16List.sublistView(bytes, 0, usable);
  }

  final view = ByteData.sublistView(bytes, 0, usable);
  final out = Int16List(usable ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = view.getInt16(i * 2, Endian.little);
  }
  return out;
}
