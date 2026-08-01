import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Server-Sent Events decoding for MiniClosedAI's three streaming endpoints.
///
/// The server's frames are deliberately simple — unnamed `data: <json>` blocks
/// separated by a blank line, no `event:` names, no `id:`, no reconnection
/// semantics. That's why this is 40 lines of parsing instead of a dependency:
/// every SSE package on pub.dev implements `Last-Event-ID` reconnection and
/// named events we don't use, and none of them would carry our HttpClient's
/// certificate callback.
///
/// The browser client does the same thing in about twelve lines
/// (static/app.js:4066-4080). This version is hardened in three ways that
/// matter on a phone:
///
///  1. **Chunked UTF-8 decoding.** Decoding each socket read independently
///     corrupts any multi-byte character that straddles a TCP boundary — a real
///     hazard with a multilingual bot, and one that only shows up under load.
///     `utf8.decoder.bind()` carries the partial sequence across reads.
///  2. **Malformed frames are skipped, not fatal.** One bad JSON frame must not
///     kill a call that's otherwise fine.
///  3. **The residual buffer is flushed on close**, so a final frame that
///     arrives without its trailing blank line still gets delivered.
///
/// This never synthesises an `{end}` frame. "Stream closed without end" is a
/// real condition the consumers handle in a `finally` block — inventing a
/// terminal frame here would hide dropped connections.
Stream<Map<String, dynamic>> decodeSse(Stream<List<int>> bytes) async* {
  // allowMalformed: one corrupt byte degrades a character, it doesn't throw
  // away the rest of the conversation.
  final chars = const Utf8Decoder(allowMalformed: true).bind(bytes);

  var buffer = '';

  Iterable<Map<String, dynamic>> drain({required bool flush}) sync* {
    while (true) {
      final split = _findSeparator(buffer);
      if (split == null) break;
      final frame = buffer.substring(0, split.index);
      buffer = buffer.substring(split.index + split.length);
      final decoded = _decodeFrame(frame);
      if (decoded != null) yield decoded;
    }
    if (flush && buffer.trim().isNotEmpty) {
      final decoded = _decodeFrame(buffer);
      buffer = '';
      if (decoded != null) yield decoded;
    }
  }

  await for (final chunk in chars) {
    buffer += chunk;
    yield* Stream.fromIterable(drain(flush: false).toList());
  }
  yield* Stream.fromIterable(drain(flush: true).toList());
}

class _Separator {
  const _Separator(this.index, this.length);
  final int index;
  final int length;
}

/// Finds the earliest frame separator. The server emits `\n\n`, but a reverse
/// proxy in front of it could normalise line endings, so `\r\n\r\n` counts too.
_Separator? _findSeparator(String buffer) {
  final lf = buffer.indexOf('\n\n');
  final crlf = buffer.indexOf('\r\n\r\n');
  if (lf < 0 && crlf < 0) return null;
  if (crlf < 0) return _Separator(lf, 2);
  if (lf < 0) return _Separator(crlf, 4);
  // Both present — take whichever comes first. On a tie, `\r\n\r\n` starts one
  // character earlier than the `\n\n` inside it, so it wins by position anyway.
  return crlf < lf ? _Separator(crlf, 4) : _Separator(lf, 2);
}

/// Turns one raw frame into a decoded JSON object, or null if it isn't one.
Map<String, dynamic>? _decodeFrame(String frame) {
  final dataLines = <String>[];

  for (final rawLine in frame.split('\n')) {
    final line = rawLine.endsWith('\r')
        ? rawLine.substring(0, rawLine.length - 1)
        : rawLine;
    if (line.isEmpty) continue;
    // Comment / heartbeat. Servers use these to keep idle connections warm.
    if (line.startsWith(':')) continue;
    if (!line.startsWith('data:')) continue; // ignore event:, id:, retry:
    var value = line.substring(5);
    // The SSE spec strips exactly one leading space after the colon.
    if (value.startsWith(' ')) value = value.substring(1);
    dataLines.add(value);
  }

  if (dataLines.isEmpty) return null;

  final payload = dataLines.join('\n');
  if (payload.trim().isEmpty) return null;

  try {
    final decoded = jsonDecode(payload);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return decoded.cast<String, dynamic>();
    return null; // a bare scalar or list isn't a frame we understand
  } catch (_) {
    // Skip and keep going — never let one bad frame end the stream.
    if (kDebugMode) {
      debugPrint('sse: dropped unparseable frame: '
          '${payload.length > 120 ? '${payload.substring(0, 120)}…' : payload}');
    }
    return null;
  }
}
