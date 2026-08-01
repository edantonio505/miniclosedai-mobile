import 'package:flutter/foundation.dart';

import '../data/api_client.dart';
import '../models/models.dart';

/// The bot list — the app's home screen.
///
/// Also the natural place to cache two facts the rest of the app asks about:
/// the instance name (for the app bar) and whether voice is available at all.
/// Both come free with the first load, so nothing pays an extra round trip.
class BotListState extends ChangeNotifier {
  BotListState(this._api);

  final ApiClient _api;

  List<Bot> bots = const [];
  bool loading = false;
  String? error;

  /// False when the server has no voice backend configured, which makes
  /// `GET /api/voices` answer 404 by design (app.py:4584). The chat screen
  /// hides its mic and call actions rather than offering something that
  /// cannot work.
  bool voiceAvailable = false;
  bool voiceChecked = false;

  InstanceInfo? instance;

  bool get isEmpty => !loading && error == null && bots.isEmpty;

  Future<void> refresh() async {
    loading = true;
    error = null;
    notifyListeners();
    try {
      bots = await _api.listBots();
      error = null;
    } catch (e) {
      error = describeNetworkError(e);
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// One-time capability probe, run alongside the first list load. Failures
  /// here are non-fatal — a server that can't answer these still lists bots
  /// fine, so nothing is surfaced as an error.
  Future<void> probeCapabilities({bool force = false}) async {
    if (voiceChecked && !force) return;
    try {
      instance = await _api.getInstance();
    } catch (_) {
      // Cosmetic only — the app bar falls back to "MiniClosedAI".
    }
    try {
      voiceAvailable = (await _api.listVoices()) != null;
    } catch (_) {
      // Treat an unreachable voice check as "no voice" rather than blocking
      // the whole screen on it.
      voiceAvailable = false;
    }
    voiceChecked = true;
    notifyListeners();
  }

  /// Called after a conversation changes so the list's ordering and
  /// "updated N ago" labels stay honest. Silent — a failure here must never
  /// interrupt what the user was doing.
  Future<void> refreshQuietly() async {
    try {
      bots = await _api.listBots();
      notifyListeners();
    } catch (_) {
      // Ignored by design.
    }
  }

  /// Drops cached state when the server address changes, so the old server's
  /// bots don't linger on screen while the new one loads.
  void reset() {
    bots = const [];
    error = null;
    loading = false;
    voiceAvailable = false;
    voiceChecked = false;
    instance = null;
    notifyListeners();
  }
}
