import 'package:flutter_test/flutter_test.dart';
import 'package:miniclosedai_mobile/models/models.dart';
import 'package:miniclosedai_mobile/models/stream_frame.dart';

/// Fixtures are transcribed from the server's own code and docstrings
/// (app.py, db.py) so they can't drift into wishful thinking.
void main() {
  group('parseServerTime', () {
    test('parses SQLite row timestamps as UTC', () {
      // db.py:50-51 — datetime('now') is UTC, but the string carries no zone
      // marker. Reading it as local time would skew every relative label.
      final t = parseServerTime('2026-07-29 05:01:45');
      expect(t, isNotNull);
      expect(t!.toUtc().year, 2026);
      expect(t.toUtc().month, 7);
      expect(t.toUtc().day, 29);
      expect(t.toUtc().hour, 5);
      expect(t.toUtc().minute, 1);
      expect(t.toUtc().second, 45);
    });

    test('parses ISO edited_at with a Z', () {
      // app.py:2779 writes a genuinely different format from the row columns.
      final t = parseServerTime('2026-07-29T05:01:45Z');
      expect(t, isNotNull);
      expect(t!.toUtc().hour, 5);
    });

    test('respects an explicit offset instead of forcing UTC', () {
      final t = parseServerTime('2026-07-29T05:01:45+02:00');
      expect(t, isNotNull);
      expect(t!.toUtc().hour, 3);
    });

    test('returns null rather than throwing on junk', () {
      expect(parseServerTime(null), isNull);
      expect(parseServerTime(''), isNull);
      expect(parseServerTime('not a date'), isNull);
      expect(parseServerTime('2026-13-45 99:99:99'), isNull);
    });

    test('both server formats land on the same instant', () {
      final row = parseServerTime('2026-07-29 05:01:45');
      final iso = parseServerTime('2026-07-29T05:01:45Z');
      expect(row, isNotNull);
      expect(iso, isNotNull);
      expect(row!.toUtc(), iso!.toUtc());
    });
  });

  group('decodeDataUrl', () {
    test('decodes an inline base64 avatar', () {
      // "Hi" -> SGk=
      final bytes = decodeDataUrl('data:image/png;base64,SGk=');
      expect(bytes, isNotNull);
      expect(String.fromCharCodes(bytes!), 'Hi');
    });

    test('returns null for null, non-data URLs and malformed payloads', () {
      expect(decodeDataUrl(null), isNull);
      expect(decodeDataUrl(''), isNull);
      expect(decodeDataUrl('https://example.com/a.png'), isNull);
      expect(decodeDataUrl('data:image/png;base64,'), isNull);
      expect(decodeDataUrl('data:image/png;base64,!!!not base64!!!'), isNull);
      expect(decodeDataUrl('no comma here'), isNull);
    });
  });

  group('Bot.fromJson', () {
    test('reads the list-endpoint shape', () {
      // app.py:1818 selects exactly these columns — no messages, no generating.
      final bot = Bot.fromJson({
        'id': 111,
        'title': 'deeptest',
        'model': 'deepseek-v4-pro',
        'backend_id': 20,
        'avatar': null,
        'app_id': null,
        'updated_at': '2026-07-29 05:01:45',
      });
      expect(bot.id, 111);
      expect(bot.title, 'deeptest');
      expect(bot.model, 'deepseek-v4-pro');
      expect(bot.backendId, 20);
      expect(bot.appId, isNull);
      expect(bot.updatedAt, isNotNull);
      expect(bot.avatarBytes, isNull);
    });

    test('survives a row with everything nullable missing', () {
      final bot = Bot.fromJson({'id': 2, 'title': 'x'});
      expect(bot.model, isNull);
      expect(bot.updatedAt, isNull);
      expect(bot.avatarBytes, isNull);
    });

    test('falls back to a placeholder title', () {
      expect(Bot.fromJson({'id': 3, 'title': ''}).title, 'Untitled bot');
      expect(Bot.fromJson({'id': 3}).title, 'Untitled bot');
    });

    test('caches decoded avatar bytes', () {
      final bot = Bot.fromJson({
        'id': 4,
        'title': 'a',
        'avatar': 'data:image/png;base64,SGk=',
      });
      expect(identical(bot.avatarBytes, bot.avatarBytes), isTrue);
    });
  });

  group('ChatMessage.fromJson — polymorphic content', () {
    test('plain string content', () {
      final m = ChatMessage.fromJson({'role': 'user', 'content': 'Hello!'});
      expect(m.displayText, 'Hello!');
      expect(m.isUser, isTrue);
      expect(m.attachments, isEmpty);
    });

    test('prefers display_text over a parts array', () {
      // app.py:3633-3696 — content becomes an OpenAI parts array and the
      // human's actual typing moves to display_text.
      final m = ChatMessage.fromJson({
        'role': 'user',
        'content': [
          {'type': 'text', 'text': '[Attached: spec.pdf]\nbody\n\nwhat is this?'},
          {
            'type': 'image_url',
            'image_url': {'url': 'data:image/png;base64,AAA'}
          },
        ],
        'display_text': 'what is this?',
        'attachments': [
          {
            'name': 'spec.pdf',
            'kind': 'pdf',
            'page_count': 12,
            'char_count': 8123,
            'truncated': true
          },
          {'name': 'shot.png', 'kind': 'image', 'mime': 'image/png'},
        ],
      });
      expect(m.displayText, 'what is this?');
      expect(m.attachments.length, 2);
      expect(m.attachments.first.name, 'spec.pdf');
      expect(m.attachments.first.pageCount, 12);
      expect(m.attachments.first.truncated, isTrue);
      expect(m.attachments[1].mime, 'image/png');
    });

    test('falls back to joined text parts when display_text is absent', () {
      final m = ChatMessage.fromJson({
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'first'},
          {'type': 'text', 'text': 'second'},
          {'type': 'image_url', 'image_url': {'url': 'data:image/png;base64,A'}},
        ],
      });
      expect(m.displayText, 'first\n\nsecond');
      expect(m.imagePartCount, 1);
    });

    test('yields empty text rather than throwing on unexpected content', () {
      // The crash this guards against is `content as String` on a parts array.
      expect(ChatMessage.fromJson({'role': 'assistant'}).displayText, '');
      expect(
          ChatMessage.fromJson({'role': 'assistant', 'content': null})
              .displayText,
          '');
      expect(
          ChatMessage.fromJson({'role': 'assistant', 'content': 42})
              .displayText,
          '');
      expect(
          ChatMessage.fromJson({'role': 'assistant', 'content': []})
              .displayText,
          '');
    });

    test('reads edit metadata', () {
      final m = ChatMessage.fromJson({
        'role': 'user',
        'content': 'new text',
        'edited': true,
        'edited_at': '2026-07-29T05:01:45Z',
        'original_content': 'old text',
      });
      expect(m.edited, isTrue);
      expect(m.editedAt, isNotNull);
    });

    test('defaults an absent role to assistant', () {
      expect(ChatMessage.fromJson({'content': 'x'}).role, 'assistant');
    });
  });

  group('Conversation.fromJson', () {
    test('reads the detail shape including generating', () {
      final c = Conversation.fromJson({
        'id': 111,
        'title': 'deeptest',
        'model': 'deepseek-v4-pro',
        'system_prompt': 'You are helpful.',
        'messages': [
          {'role': 'user', 'content': 'hi'},
          {'role': 'assistant', 'content': 'hello'},
        ],
        'voice_settings': {
          'voice_id': 'ambarella',
          'voice_backend_id': 30,
          'language': 'en'
        },
        'generating': true,
        'updated_at': '2026-07-29 05:01:45',
      });
      expect(c.messages.length, 2);
      expect(c.generating, isTrue);
      expect(c.voiceSettings?.voiceId, 'ambarella');
      expect(c.voiceSettings?.voiceBackendId, 30);
    });

    test('treats a missing messages array as empty, not an error', () {
      final c = Conversation.fromJson({'id': 1, 'title': 'x'});
      expect(c.messages, isEmpty);
      expect(c.generating, isFalse);
      expect(c.voiceSettings, isNull);
    });

    test('empty voice_settings decodes to all-null', () {
      final c = Conversation.fromJson(
          {'id': 1, 'title': 'x', 'voice_settings': <String, dynamic>{}});
      expect(c.voiceSettings, isNotNull);
      expect(c.voiceSettings!.voiceId, isNull);
      expect(c.voiceSettings!.language, isNull);
    });
  });

  group('StreamFrame.parse', () {
    test('classifies every documented frame kind', () {
      expect(StreamFrame.parse({'chunk': 'a'}).kind, FrameKind.chunk);
      expect(StreamFrame.parse({'thinking': 'a'}).kind, FrameKind.thinking);
      expect(StreamFrame.parse({'error': 'boom'}).kind, FrameKind.error);
      expect(StreamFrame.parse({'end': true}).kind, FrameKind.end);
      expect(StreamFrame.parse({'status': 'thinking'}).kind, FrameKind.status);
      expect(StreamFrame.parse({'transcript': 'hi'}).kind,
          FrameKind.transcript);
      expect(StreamFrame.parse({'audio_chunk_b64': 'AAA'}).kind,
          FrameKind.audio);
      expect(StreamFrame.parse({'thinking_truncated': true}).kind,
          FrameKind.thinkingTruncated);
      expect(StreamFrame.parse({'something_new': 1}).kind, FrameKind.unknown);
    });

    test('end wins over a co-occurring error so streams always terminate', () {
      final f = StreamFrame.parse({'end': true, 'error': 'late failure'});
      expect(f.kind, FrameKind.end);
    });

    test('reads audio sample rate, defaulting to null when absent', () {
      expect(
          StreamFrame.parse({'audio_chunk_b64': 'AAA', 'sample_rate': 22050})
              .intValue,
          22050);
      expect(StreamFrame.parse({'audio_chunk_b64': 'AAA'}).intValue, isNull);
    });

    test('truncated is null on voice end frames and bool on chat ones', () {
      expect(StreamFrame.parse({'end': true}).truncated, isNull);
      expect(
          StreamFrame.parse({'end': true, 'truncated': false}).truncated,
          isFalse);
    });

    test('an empty transcript frame is still a transcript', () {
      // app.py:4721 — empty ASR result emits {"transcript": ""} then {"end"}.
      final f = StreamFrame.parse({'transcript': ''});
      expect(f.kind, FrameKind.transcript);
      expect(f.text, '');
    });

    test('thinking_truncated limit is null on the resilient path', () {
      // app.py:4027 omits reason/limit; app.py:4173 includes them.
      expect(StreamFrame.parse({'thinking_truncated': true}).intValue, isNull);
      expect(
          StreamFrame.parse({
            'thinking_truncated': true,
            'reason': 'max_thinking_tokens',
            'limit': 512
          }).intValue,
          512);
    });
  });

  group('statusLabel', () {
    test('maps the server vocabulary', () {
      expect(statusLabel('searching_knowledge'), 'Searching knowledge…');
      expect(statusLabel('thinking'), 'Thinking…');
      expect(statusLabel('listening'), 'Listening');
      expect(statusLabel(null), '');
      expect(statusLabel(''), '');
    });

    test('passes through an unrecognised status rather than blanking it', () {
      expect(statusLabel('brand_new_phase'), 'brand_new_phase');
    });
  });
}
