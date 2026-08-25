import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:miniclosedai_mobile/data/api_client.dart';
import 'package:miniclosedai_mobile/data/image_capture.dart';
import 'package:miniclosedai_mobile/models/models.dart';

/// The wire shape here is transcribed from the server's own `AttachmentSpec`
/// in /openapi.json. `ConversationChatRequest` is `extra="forbid"`, so a stray
/// key is a 422 rather than something the server quietly ignores — which is
/// why the exact key set is asserted rather than just spot-checked.
void main() {
  Uint8List bytes(int n) => Uint8List.fromList(List.filled(n, 7));

  group('OutgoingAttachment', () {
    test('serialises exactly the keys AttachmentSpec declares', () {
      final json = OutgoingAttachment(
        name: 'scan.jpg',
        bytes: bytes(3),
        mime: 'image/jpeg',
      ).toJson();

      expect(json.keys.toSet(), {'name', 'kind', 'mime', 'data_url'});
      expect(json['name'], 'scan.jpg');
      expect(json['kind'], 'image');
      expect(json['mime'], 'image/jpeg');
      expect(json['data_url'],
          'data:image/jpeg;base64,${base64Encode(bytes(3))}');
    });

    test('the data URL round-trips through the app decoder', () {
      final payload = bytes(64);
      final json = OutgoingAttachment(
        name: 'x.png',
        bytes: payload,
        mime: 'image/png',
      ).toJson();
      expect(decodeDataUrl(json['data_url'] as String), payload);
    });

    test('clamps a name to the server maxLength of 400', () {
      final json = OutgoingAttachment(
        name: 'a' * 900,
        bytes: bytes(1),
        mime: 'image/jpeg',
      ).toJson();
      expect((json['name'] as String).length, 400);
    });

    test('never emits an empty name, which violates minLength 1', () {
      final json = OutgoingAttachment(
        name: '   ',
        bytes: bytes(1),
        mime: 'image/jpeg',
      ).toJson();
      expect(json['name'], 'image');
    });
  });

  group('ImageCapture.mimeFor', () {
    test('maps the extensions a picker can hand back', () {
      expect(ImageCapture.mimeFor('a.png'), 'image/png');
      expect(ImageCapture.mimeFor('A.PNG'), 'image/png');
      expect(ImageCapture.mimeFor('a.webp'), 'image/webp');
      expect(ImageCapture.mimeFor('a.HEIC'), 'image/heic');
    });

    test('defaults to JPEG', () {
      // Setting imageQuality makes the plugin re-encode as JPEG, so an odd
      // extension is far more likely to be a JPEG than an exotic format.
      expect(ImageCapture.mimeFor('IMG_0001'), 'image/jpeg');
      expect(ImageCapture.mimeFor('a.jpg'), 'image/jpeg');
    });
  });

  group('extractTranscript', () {
    // /voice/transcribe declares no response schema in the server's OpenAPI,
    // so the key is not contractual and the parse has to be defensive. This is
    // the seam the voice-plus-picture turn depends on: no transcript means the
    // image stays staged rather than being sent with no question attached.
    test('prefers the key the voice stream uses', () {
      expect(extractTranscript({'transcript': 'what is this'}), 'what is this');
    });

    test('falls back to text', () {
      expect(extractTranscript({'text': 'hello'}), 'hello');
      expect(
        extractTranscript({'transcript': '  ', 'text': 'hello'}),
        'hello',
      );
    });

    test('trims, since a trailing newline would reach the model', () {
      expect(extractTranscript({'transcript': ' hi \n'}), 'hi');
    });

    test('returns null rather than a plausible wrong string', () {
      expect(extractTranscript(null), isNull);
      expect(extractTranscript({}), isNull);
      expect(extractTranscript({'transcript': ''}), isNull);
      expect(extractTranscript({'other': 'x'}), isNull);
      expect(extractTranscript(42), isNull);
    });

    test('accepts a bare string body', () {
      expect(extractTranscript('spoken words'), 'spoken words');
      expect(extractTranscript('   '), isNull);
    });
  });

  group('ChatMessage inline images', () {
    String dataUrl(int n) =>
        'data:image/jpeg;base64,${base64Encode(bytes(n))}';

    Map<String, dynamic> turnWith(List<String> urls) => {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'what is this'},
            for (final u in urls)
              {
                'type': 'image_url',
                'image_url': {'url': u},
              },
          ],
        };

    test('decodes an inline image and keeps the caption', () {
      final m = ChatMessage.fromJson(turnWith([dataUrl(32)]));
      expect(m.displayText, 'what is this');
      expect(m.imagePartCount, 1);
      expect(m.imageBytes.single, bytes(32));
    });

    test('counts but does not decode an oversized image', () {
      // A browser upload can be the untouched original; decoding a stack of
      // those would exhaust memory, so it stays a count.
      final huge = dataUrl(ChatMessage.maxInlineImageBytes + 1024);
      final m = ChatMessage.fromJson(turnWith([huge]));
      expect(m.imagePartCount, 1);
      expect(m.imageBytes, isEmpty);
    });

    test('caps how many images one turn decodes', () {
      final m = ChatMessage.fromJson(
          turnWith(List.filled(ChatMessage.maxInlineImages + 3, dataUrl(16))));
      expect(m.imagePartCount, ChatMessage.maxInlineImages + 3);
      expect(m.imageBytes.length, ChatMessage.maxInlineImages);
    });

    test('skips remote URLs rather than trying to fetch them', () {
      final m = ChatMessage.fromJson(
          turnWith(['https://example.invalid/a.jpg']));
      expect(m.imagePartCount, 1);
      expect(m.imageBytes, isEmpty);
    });

    test('survives a malformed image part', () {
      final m = ChatMessage.fromJson({
        'role': 'user',
        'content': [
          {'type': 'image_url'},
          {'type': 'image_url', 'image_url': 'not a map'},
          {'type': 'image_url', 'image_url': <String, dynamic>{'url': 7}},
          {'type': 'image_url', 'image_url': {'url': 'data:image/jpeg;base64'}},
        ],
      });
      expect(m.imagePartCount, 4);
      expect(m.imageBytes, isEmpty);
    });

    test('a plain string turn is unaffected', () {
      final m = ChatMessage.fromJson(const {
        'role': 'assistant',
        'content': 'hello',
      });
      expect(m.displayText, 'hello');
      expect(m.imagePartCount, 0);
      expect(m.imageBytes, isEmpty);
    });

    test('a local turn carries its thumbnails', () {
      final m = ChatMessage.local(
        role: 'user',
        text: '',
        images: [bytes(8)],
      );
      expect(m.imagePartCount, 1);
      expect(m.imageBytes.single, bytes(8));
    });
  });
}
