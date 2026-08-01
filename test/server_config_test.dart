import 'package:flutter_test/flutter_test.dart';
import 'package:miniclosedai_mobile/models/models.dart';

/// The Settings screen is the first thing a user touches after installing, and
/// nothing else in the app works until it produces a correct base URL. People
/// paste whole URLs into the host field constantly, so sanitisation is load
/// bearing rather than a nicety.
void main() {
  const base = ServerConfig();

  group('defaults', () {
    test('are unconfigured but sensible', () {
      expect(base.host, '');
      expect(base.isConfigured, isFalse);
      expect(base.scheme, 'https');
      expect(base.port, 8095);
      // MiniClosedAI's dev server is self-signed, so refusing it by default
      // would make a fresh install fail its very first request.
      expect(base.allowBadCert, isTrue);
    });
  });

  group('baseUrl', () {
    test('composes scheme, host and port', () {
      const c = ServerConfig(scheme: 'https', host: '192.168.0.5', port: 8095);
      expect(c.baseUrl, 'https://192.168.0.5:8095');
    });

    test('brackets a bare IPv6 literal', () {
      const c = ServerConfig(scheme: 'http', host: 'fe80::1', port: 8095);
      expect(c.baseUrl, 'http://[fe80::1]:8095');
    });

    test('does not double-bracket an already-bracketed literal', () {
      const c = ServerConfig(host: '[fe80::1]', port: 8095);
      expect(c.baseUrl, 'https://[fe80::1]:8095');
    });
  });

  group('sanitize', () {
    test('keeps a plain host and typed port', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: '192.168.0.5', rawPort: '8095');
      expect(c.host, '192.168.0.5');
      expect(c.port, 8095);
      expect(c.baseUrl, 'https://192.168.0.5:8095');
    });

    test('absorbs a pasted https:// prefix as the scheme', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: 'https://192.168.0.5', rawPort: '8095');
      expect(c.scheme, 'https');
      expect(c.host, '192.168.0.5');
    });

    test('absorbs a pasted http:// prefix and switches scheme', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: 'http://10.0.0.9', rawPort: '8095');
      expect(c.scheme, 'http');
      expect(c.host, '10.0.0.9');
    });

    test('absorbs a pasted :port suffix, overriding the port field', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: '192.168.0.5:9000', rawPort: '8095');
      expect(c.host, '192.168.0.5');
      expect(c.port, 9000);
    });

    test('handles a whole pasted URL with trailing slash', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: 'https://myserver.local:8095/', rawPort: '80');
      expect(c.scheme, 'https');
      expect(c.host, 'myserver.local');
      expect(c.port, 8095);
      expect(c.baseUrl, 'https://myserver.local:8095');
    });

    test('strips a path the paste dragged along', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: 'https://host.local:8095/api/conversations',
          rawPort: '8095');
      expect(c.host, 'host.local');
      expect(c.port, 8095);
    });

    test('trims surrounding whitespace', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: '  192.168.0.5  ', rawPort: ' 8095 ');
      expect(c.host, '192.168.0.5');
      expect(c.port, 8095);
    });

    test('unbracketed IPv6 is left intact, not read as host:port', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: 'fe80::1', rawPort: '8095');
      expect(c.host, 'fe80::1');
      expect(c.port, 8095);
    });

    test('bracketed IPv6 with a port splits correctly', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: '[fe80::1]:9000', rawPort: '8095');
      expect(c.host, 'fe80::1');
      expect(c.port, 9000);
      expect(c.baseUrl, 'https://[fe80::1]:9000');
    });

    test('bracketed IPv6 without a port keeps the typed port', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: '[fe80::1]', rawPort: '8095');
      expect(c.host, 'fe80::1');
      expect(c.port, 8095);
    });

    test('falls back to the previous port when the input is not a number', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: 'host.local', rawPort: 'not a port');
      expect(c.port, 8095);
    });

    test('rejects an out-of-range port', () {
      final c = ServerConfig.sanitize(
          base: base, rawHost: 'host.local', rawPort: '99999');
      expect(c.port, 8095);
    });

    test('blank token and STUN normalise to null, not empty strings', () {
      final c = ServerConfig.sanitize(
        base: base,
        rawHost: 'host.local',
        rawPort: '8095',
        rawToken: '   ',
        rawStun: '',
      );
      expect(c.token, isNull);
      expect(c.stunUrl, isNull);
    });

    test('keeps a real token, trimmed', () {
      final c = ServerConfig.sanitize(
        base: base,
        rawHost: 'host.local',
        rawPort: '8095',
        rawToken: '  abc123  ',
      );
      expect(c.token, 'abc123');
    });

    test('carries allowBadCert forward from the base config', () {
      const strict = ServerConfig(allowBadCert: false);
      final c = ServerConfig.sanitize(
          base: strict, rawHost: 'host.local', rawPort: '8095');
      expect(c.allowBadCert, isFalse);
    });
  });

  group('copyWith', () {
    test('changes one field and leaves the rest alone', () {
      const c = ServerConfig(host: 'a.local', port: 1234, token: 't');
      final d = c.copyWith(host: 'b.local');
      expect(d.host, 'b.local');
      expect(d.port, 1234);
      expect(d.token, 't');
    });

    test('clearToken removes a token that copyWith could not null out', () {
      const c = ServerConfig(host: 'a.local', token: 't');
      expect(c.copyWith(clearToken: true).token, isNull);
      // Passing null alone must NOT clear it — that's the whole reason the
      // explicit flag exists.
      expect(c.copyWith(token: null).token, 't');
    });

    test('clearStun blanks the STUN server for LAN-only use', () {
      const c = ServerConfig(host: 'a.local');
      expect(c.copyWith(clearStun: true).stunUrl, isNull);
    });
  });
}
