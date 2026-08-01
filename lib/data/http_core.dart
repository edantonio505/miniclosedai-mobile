import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../models/models.dart';

/// The single HTTP client for the entire app.
///
/// ## Why dart:io HttpClient and not package:http
///
/// `package:http`'s convenience API (`http.get`, `http.post`) buffers the whole
/// response before completing its future. An SSE response never completes, so
/// those futures never resolve — the app would just hang. Three subsystems here
/// stream (chat, voice, call), so buffering is not an option.
///
/// `HttpClient` also gives us two things we specifically need:
///
///  * `badCertificateCallback`, the only hook for accepting MiniClosedAI's
///    self-signed dev certificate.
///  * the status code BEFORE the body is consumed. That matters because
///    `/chat/stream` answers a conflict with a 409 whose body is JSON, not SSE
///    — we have to know which one we're about to parse.
///
/// `package:http` is still a dependency, used for exactly one job: encoding the
/// multipart body on `/voice/turn`. Hand-rolling multipart boundaries is the
/// kind of byte-level code that is silently wrong in ways you can't see without
/// running it, and this project can't run anything. [multipart] wraps the SAME
/// [raw] client, so it inherits the certificate policy rather than opening a
/// second one with different rules.
///
/// ## Certificate policy
///
/// The callback closes over live settings instead of a snapshot, so toggling
/// "Allow self-signed certificates" takes effect on the next request with no
/// client rebuild and no reconnect.
///
/// It is scoped to the configured host:port rather than being a blanket
/// `=> true`. Point the app at a public HTTPS server later and a MITM on some
/// *other* host is still rejected — the exemption only ever covers the box you
/// deliberately configured.
///
/// Note this fires for hostname/SAN mismatches too, which is the actual failure
/// mode here: MiniClosedAI's `dev.sh` bakes a certificate covering `localhost`,
/// `127.0.0.1` and one LAN IP, and a phone is rarely connecting by any of them.
///
/// One consequence worth knowing: `dart:io` TLS is Dart's own BoringSSL on both
/// Android and iOS — it does not go through `NSURLSession`. iOS App Transport
/// Security therefore never sees this traffic, so no `NSAllowsArbitraryLoads`
/// is needed. (Android's cleartext block DOES still apply to `http://`; see
/// PLATFORM_SETUP.md.)
class HttpCore {
  const HttpCore._();

  /// Supplies the current config to the certificate callback. Wired up by
  /// AppState at boot so this file doesn't have to import the state layer and
  /// create an import cycle.
  static ServerConfig Function()? configProvider;

  static final HttpClient raw = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    // MUST stay below the server's keep-alive timeout. `idleTimeout` governs
    // how long an *idle pooled* connection is kept for reuse — it has nothing
    // to do with the gap between SSE frames, which is what an earlier 90s value
    // here was trying (and failing) to protect. An active response is never
    // reaped by this.
    //
    // uvicorn closes idle keep-alive connections after 5s
    // (`--timeout-keep-alive`, default 5). At 90s, dart:io kept sockets the
    // server had already dropped, reused one on the next request, and got EOF:
    //   HttpException: Connection closed before full header was received
    // which `describeNetworkError` renders as the misleading "make sure the
    // scheme matches". Symptom was a chat turn failing whenever the user paused
    // more than ~5s between messages.
    ..idleTimeout = const Duration(seconds: 3)
    ..userAgent = 'miniclosedai-mobile/0.1'
    ..badCertificateCallback = _allowBadCertificate;

  /// Same client, wearing a package:http face. Multipart only.
  static final http.Client multipart = IOClient(raw);

  static bool _allowBadCertificate(
      X509Certificate cert, String host, int port) {
    final config = configProvider?.call();
    if (config == null) return false;
    if (!config.allowBadCert) return false;
    // Only the server the user configured, never a blanket exemption.
    return host == config.host && port == config.port;
  }
}
