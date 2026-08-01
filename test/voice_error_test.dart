import 'package:flutter_test/flutter_test.dart';
import 'package:miniclosedai_mobile/data/api_client.dart';

/// Voice `{error}` frames arrive on a 200 response — the SSE has already
/// started by the time the server discovers the voice backend is broken — so
/// an upstream 502 reaches the app as frame text, not as an HTTP status. These
/// strings are the only thing the user sees when voice fails, which makes them
/// worth testing.
///
/// Fixtures are verbatim from a real failure against a voice backend whose ASR
/// was down while its TTS stayed up.
void main() {
  group('describeVoiceError', () {
    const asr502 = "ASR failed: Server error '502 Bad Gateway' for url "
        "'https://app.interdataresearch.ai/transcribe'\n"
        'For more information check: '
        'https://developer.mozilla.org/en-US/docs/Web/HTTP/Status/502';

    test('strips the MDN link out of an ASR failure', () {
      final message = describeVoiceError(asr502);
      expect(message, isNot(contains('developer.mozilla.org')));
      expect(message, isNot(contains('For more information')));
    });

    test('explains an ASR 502 in terms the user can act on', () {
      final message = describeVoiceError(asr502);
      expect(message.toLowerCase(), contains('speech recognition'));
      // The reassuring half matters: text chat and TTS are unaffected, and
      // without saying so the user assumes the whole server is down.
      expect(message.toLowerCase(), contains('text chat'));
    });

    test('recognises the gateway failure by its body text too', () {
      final message =
          describeVoiceError('ASR failed: all voice backends failed');
      expect(message.toLowerCase(), contains('speech recognition'));
    });

    test('distinguishes an ASR timeout from an ASR outage', () {
      final message =
          describeVoiceError('ASR failed: ReadTimeout on /transcribe');
      expect(message.toLowerCase(), contains('timed out'));
      expect(message.toLowerCase(), contains('try again'));
    });

    test('treats a TTS failure as partial, not total', () {
      final message = describeVoiceError('TTS: sentence 3 failed to synthesise');
      expect(message.toLowerCase(), contains('reply came through'));
    });

    test('points a bad voice id at the web UI', () {
      final message =
          describeVoiceError('voice choice: unknown voice "ambarella"');
      expect(message.toLowerCase(), contains('voice'));
      expect(message, contains('web UI'));
    });

    test('passes through an unrecognised error rather than blanking it', () {
      final message = describeVoiceError('something entirely new went wrong');
      expect(message, 'something entirely new went wrong');
    });

    test('collapses whitespace so the banner stays one readable block', () {
      final message = describeVoiceError('weird   error\n\nwith    gaps');
      expect(message, 'weird error with gaps');
    });

    test('handles null and empty without throwing', () {
      expect(describeVoiceError(null), isNotEmpty);
      expect(describeVoiceError(''), isNotEmpty);
      expect(describeVoiceError('   '), isNotEmpty);
    });
  });
}
