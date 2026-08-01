import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/api_client.dart';
import '../models/models.dart';

/// Where the server lives, and whether we can actually reach it.
///
/// This is the first screen a user meets after installing the APK — the phone
/// has no idea where MiniClosedAI is running — so it carries more diagnostic
/// weight than a settings screen normally would.
class SettingsState extends ChangeNotifier {
  SettingsState();

  static const _kScheme = 'server_scheme';
  static const _kHost = 'server_host';
  static const _kPort = 'server_port';
  static const _kToken = 'server_token';
  static const _kAllowBadCert = 'server_allow_bad_cert';
  static const _kStun = 'server_stun_url';
  static const _kTurnUrl = 'server_turn_url';
  static const _kTurnUser = 'server_turn_username';
  static const _kTurnCred = 'server_turn_credential';

  ServerConfig _config = const ServerConfig();
  ServerConfig get config => _config;

  bool get isConfigured => _config.isConfigured;

  bool _loaded = false;
  bool get loaded => _loaded;

  ConnectionReport? _report;
  ConnectionReport? get report => _report;

  bool _testing = false;
  bool get testing => _testing;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _config = ServerConfig(
      scheme: prefs.getString(_kScheme) ?? 'https',
      host: prefs.getString(_kHost) ?? '',
      port: prefs.getInt(_kPort) ?? 8095,
      token: prefs.getString(_kToken),
      allowBadCert: prefs.getBool(_kAllowBadCert) ?? true,
      // A stored empty string means the user deliberately blanked it for
      // LAN-only use, which is different from "never set".
      stunUrl: prefs.containsKey(_kStun)
          ? (prefs.getString(_kStun)?.isEmpty == true
              ? null
              : prefs.getString(_kStun))
          : ServerConfig.defaultStunUrl,
      turnUrl: prefs.getString(_kTurnUrl),
      turnUsername: prefs.getString(_kTurnUser),
      turnCredential: prefs.getString(_kTurnCred),
    );
    _loaded = true;
    notifyListeners();
  }

  Future<void> save(ServerConfig next) async {
    _config = next;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kScheme, next.scheme);
    await prefs.setString(_kHost, next.host);
    await prefs.setInt(_kPort, next.port);
    await prefs.setBool(_kAllowBadCert, next.allowBadCert);
    if (next.token == null) {
      await prefs.remove(_kToken);
    } else {
      await prefs.setString(_kToken, next.token!);
    }
    await prefs.setString(_kStun, next.stunUrl ?? '');

    for (final entry in {
      _kTurnUrl: next.turnUrl,
      _kTurnUser: next.turnUsername,
      _kTurnCred: next.turnCredential,
    }.entries) {
      if (entry.value == null || entry.value!.isEmpty) {
        await prefs.remove(entry.key);
      } else {
        await prefs.setString(entry.key, entry.value!);
      }
    }
  }

  Future<void> setAllowBadCert(bool value) =>
      save(_config.copyWith(allowBadCert: value));

  /// Probes the configured server and produces a per-check report.
  ///
  /// There is no `/api/health` on MiniClosedAI, so this uses three cheap
  /// endpoints that each answer a different question:
  ///
  ///  1. `/api/instance` — is anything there, and is it speaking our JSON?
  ///  2. `/api/auth/state` — is authentication on? This is the only way to
  ///     catch the grace-mode trap: with auth enabled and no token, requests
  ///     still return 200 (app.py:249-254) while being logged as connections
  ///     needing attention. A successful request proves nothing by itself.
  ///  3. `/api/voices` — is a voice backend configured? A 404 here is the
  ///     documented "no" (app.py:4584), not a failure.
  Future<ConnectionReport> testConnection(ApiClient api) async {
    _testing = true;
    _report = null;
    notifyListeners();

    final checks = <ConnectionCheck>[];
    InstanceInfo? instance;
    bool voiceAvailable = false;

    try {
      instance = await api.getInstance();
      checks.add(ConnectionCheck(
        label: 'Server reachable',
        status: CheckStatus.ok,
        detail: 'Connected to ${instance.displayName}',
      ));
    } catch (e) {
      checks.add(ConnectionCheck(
        label: 'Server reachable',
        status: CheckStatus.failed,
        detail: describeNetworkError(e),
      ));
      // Nothing downstream can succeed if we can't reach it at all.
      _report = ConnectionReport(checks: checks, reachable: false);
      _testing = false;
      notifyListeners();
      return _report!;
    }

    try {
      final auth = await api.getAuthState();
      final hasToken = (_config.token ?? '').isNotEmpty;
      if (!auth.enabled) {
        checks.add(const ConnectionCheck(
          label: 'Authentication',
          status: CheckStatus.ok,
          detail: 'Not enabled on this server — no token needed.',
        ));
      } else if (hasToken) {
        checks.add(const ConnectionCheck(
          label: 'Authentication',
          status: CheckStatus.ok,
          detail: 'Enabled, and a token is configured.',
        ));
      } else {
        checks.add(const ConnectionCheck(
          label: 'Authentication',
          status: CheckStatus.warning,
          detail: 'This server has authentication enabled but no token is set. '
              'Requests will still work, but the server logs them as '
              'connections needing attention. Paste an API token from '
              'Settings → Security in the web UI.',
        ));
      }
    } catch (e) {
      checks.add(ConnectionCheck(
        label: 'Authentication',
        status: CheckStatus.warning,
        detail: 'Could not read auth state: ${describeNetworkError(e)}',
      ));
    }

    try {
      final voices = await api.listVoices();
      if (voices == null) {
        checks.add(const ConnectionCheck(
          label: 'Voice',
          status: CheckStatus.info,
          detail: 'No voice backend configured — voice features are hidden.',
        ));
      } else {
        voiceAvailable = true;
        checks.add(ConnectionCheck(
          label: 'Voice',
          status: CheckStatus.ok,
          detail: '${voices.length} voice${voices.length == 1 ? '' : 's'} '
              'available.',
        ));
      }
    } catch (e) {
      checks.add(ConnectionCheck(
        label: 'Voice',
        status: CheckStatus.warning,
        detail: 'Voice check failed: ${describeNetworkError(e)}',
      ));
    }

    _report = ConnectionReport(
      checks: checks,
      reachable: true,
      instance: instance,
      voiceAvailable: voiceAvailable,
    );
    _testing = false;
    notifyListeners();
    return _report!;
  }

  /// Confirms this is genuinely MiniClosedAI and not something else answering
  /// on the port. Large payload, so it stays behind an explicit button.
  Future<void> deepCheck(ApiClient api) async {
    _testing = true;
    notifyListeners();
    final checks = List<ConnectionCheck>.from(_report?.checks ?? const []);
    try {
      final ok = await api.deepCheckIsMiniClosedAi();
      checks.add(ConnectionCheck(
        label: 'Server identity',
        status: ok ? CheckStatus.ok : CheckStatus.failed,
        detail: ok
            ? 'Confirmed: this is a MiniClosedAI server.'
            : 'Something is answering, but it is not MiniClosedAI.',
      ));
    } catch (e) {
      checks.add(ConnectionCheck(
        label: 'Server identity',
        status: CheckStatus.failed,
        detail: describeNetworkError(e),
      ));
    }
    _report = ConnectionReport(
      checks: checks,
      reachable: _report?.reachable ?? true,
      instance: _report?.instance,
      voiceAvailable: _report?.voiceAvailable ?? false,
    );
    _testing = false;
    notifyListeners();
  }

  void clearReport() {
    _report = null;
    notifyListeners();
  }
}

enum CheckStatus { ok, warning, failed, info }

class ConnectionCheck {
  const ConnectionCheck({
    required this.label,
    required this.status,
    required this.detail,
  });

  final String label;
  final CheckStatus status;
  final String detail;
}

class ConnectionReport {
  const ConnectionReport({
    required this.checks,
    required this.reachable,
    this.instance,
    this.voiceAvailable = false,
  });

  final List<ConnectionCheck> checks;
  final bool reachable;
  final InstanceInfo? instance;
  final bool voiceAvailable;
}
