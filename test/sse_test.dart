import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:miniclosedai_mobile/data/sse.dart';

/// The SSE parser is the highest-value thing to test here: all three streaming
/// subsystems depend on it, and its failure modes (a frame split across a TCP
/// read, a multi-byte character split across a TCP read) are invisible in
/// casual manual testing and only show up under real network conditions.
void main() {
  /// Feeds bytes as a stream of arbitrary chunks, exactly like a socket would.
  Stream<List<int>> chunked(List<String> chunks) =>
      Stream.fromIterable(chunks.map(utf8.encode));

  group('frame splitting', () {
    test('parses a single well-formed frame', () async {
      final frames =
          await decodeSse(chunked(['data: {"chunk":"hi"}\n\n'])).toList();
      expect(frames, [
        {'chunk': 'hi'}
      ]);
    });

    test('parses several frames from one chunk', () async {
      final frames = await decodeSse(chunked([
        'data: {"chunk":"a"}\n\ndata: {"chunk":"b"}\n\ndata: {"end":true}\n\n'
      ])).toList();
      expect(frames.length, 3);
      expect(frames[0]['chunk'], 'a');
      expect(frames[1]['chunk'], 'b');
      expect(frames[2]['end'], true);
    });

    test('reassembles a frame split across chunk boundaries', () async {
      // The socket does not respect frame boundaries. This is the common case,
      // not an edge case.
      final frames = await decodeSse(chunked([
        'data: {"chu',
        'nk":"hel',
        'lo"}\n',
        '\n',
      ])).toList();
      expect(frames, [
        {'chunk': 'hello'}
      ]);
    });

    test('holds a partial frame until its terminator arrives', () async {
      final frames =
          await decodeSse(chunked(['data: {"chunk":"a"}\n\ndata: {"chu']))
              .toList();
      // The trailing partial is unparseable, so only the complete frame
      // survives — it must not be emitted twice or block the first one.
      expect(frames.length, 1);
      expect(frames[0]['chunk'], 'a');
    });

    test('accepts CRLF frame separators', () async {
      final frames =
          await decodeSse(chunked(['data: {"chunk":"a"}\r\n\r\n'])).toList();
      expect(frames, [
        {'chunk': 'a'}
      ]);
    });

    test('flushes a trailing frame with no blank line', () async {
      // A server that closes immediately after its last frame.
      final frames =
          await decodeSse(chunked(['data: {"end":true}'])).toList();
      expect(frames, [
        {'end': true}
      ]);
    });
  });

  group('utf-8 handling', () {
    test('reassembles a multi-byte character split across chunks', () async {
      // "é" is 0xC3 0xA9. Splitting between those two bytes is exactly what
      // per-chunk utf8.decode() gets wrong, replacing it with U+FFFD.
      final full = utf8.encode('data: {"chunk":"héllo"}\n\n');
      final splitAt = full.indexOf(0xC3) + 1;
      final frames = await decodeSse(Stream.fromIterable([
        full.sublist(0, splitAt),
        full.sublist(splitAt),
      ])).toList();
      expect(frames.length, 1);
      expect(frames[0]['chunk'], 'héllo');
    });

    test('handles emoji and CJK payloads intact', () async {
      final frames = await decodeSse(
              chunked(['data: {"chunk":"你好 👋"}\n\n'])).toList();
      expect(frames[0]['chunk'], '你好 👋');
    });
  });

  group('tolerance', () {
    test('skips a malformed frame but keeps the stream alive', () async {
      final frames = await decodeSse(chunked([
        'data: {"chunk":"a"}\n\n',
        'data: {not json at all\n\n',
        'data: {"chunk":"b"}\n\n',
      ])).toList();
      expect(frames.length, 2);
      expect(frames[0]['chunk'], 'a');
      expect(frames[1]['chunk'], 'b');
    });

    test('ignores comments, event names, ids and retry lines', () async {
      final frames = await decodeSse(chunked([
        ': keep-alive heartbeat\n\n',
        'event: message\nid: 7\nretry: 1000\ndata: {"chunk":"a"}\n\n',
      ])).toList();
      expect(frames, [
        {'chunk': 'a'}
      ]);
    });

    test('joins multiple data lines in one frame', () async {
      final frames =
          await decodeSse(chunked(['data: {"chunk":\ndata: "split"}\n\n']))
              .toList();
      expect(frames, [
        {'chunk': 'split'}
      ]);
    });

    test('strips exactly one space after the colon', () async {
      // A payload whose own leading whitespace matters would break if we
      // trimmed greedily.
      final frames =
          await decodeSse(chunked(['data: {"chunk":"  indented"}\n\n']))
              .toList();
      expect(frames[0]['chunk'], '  indented');
    });

    test('accepts data lines with no space after the colon', () async {
      final frames =
          await decodeSse(chunked(['data:{"chunk":"a"}\n\n'])).toList();
      expect(frames[0]['chunk'], 'a');
    });

    test('drops non-object JSON payloads', () async {
      final frames = await decodeSse(chunked([
        'data: "just a string"\n\n',
        'data: [1,2,3]\n\n',
        'data: {"chunk":"a"}\n\n',
      ])).toList();
      expect(frames.length, 1);
      expect(frames[0]['chunk'], 'a');
    });

    test('yields nothing for an empty stream', () async {
      final frames = await decodeSse(const Stream<List<int>>.empty()).toList();
      expect(frames, isEmpty);
    });
  });

  group('real server payloads', () {
    // Shapes transcribed from app.py so the fixtures cannot drift from the
    // server's actual docstrings.
    test('chat stream sequence', () async {
      final frames = await decodeSse(chunked([
        'data: {"thinking": "let me see"}\n\n',
        'data: {"chunk": "Hello"}\n\n',
        'data: {"chunk": " there"}\n\n',
        'data: {"end": true, "truncated": false}\n\n',
      ])).toList();
      expect(frames.length, 4);
      expect(frames.last['end'], true);
      expect(frames.last['truncated'], false);
    });

    test('voice turn sequence', () async {
      final frames = await decodeSse(chunked([
        'data: {"transcript": "hello there", "asr_language": "en"}\n\n',
        'data: {"status": "thinking"}\n\n',
        'data: {"chunk": "Hi"}\n\n',
        'data: {"audio_chunk_b64": "AAECAw==", "sample_rate": 22050}\n\n',
        'data: {"end": true}\n\n',
      ])).toList();
      expect(frames.length, 5);
      expect(frames[0]['transcript'], 'hello there');
      expect(frames[3]['sample_rate'], 22050);
      // Voice's end frame carries no `truncated` key, unlike chat's.
      expect(frames.last.containsKey('truncated'), isFalse);
    });
  });
}
