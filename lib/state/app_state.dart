import 'package:flutter/foundation.dart';

import '../data/api_client.dart';
import '../data/http_core.dart';
import 'bot_list_state.dart';
import 'settings_state.dart';

/// The app-lifetime state holder, reachable through the global [appState]
/// singleton.
///
/// Only things that genuinely live as long as the process belong here:
/// settings, the API client, and the bot list. Per-conversation state
/// (ChatState, VoiceTurnState, CallState) is deliberately NOT here — those own
/// live sockets, microphones and peer connections, and must be disposed when
/// their screen goes away. Hanging them off a process-lifetime singleton would
/// leak a socket per conversation opened.
class AppState extends ChangeNotifier {
  AppState() {
    settings = SettingsState();
    api = ApiClient(config: () => settings.config);
    bots = BotListState(api);

    // The certificate callback needs the current config, but http_core sits
    // below the state layer and importing upward would create a cycle. Handing
    // it a getter keeps the dependency pointing one way.
    HttpCore.configProvider = () => settings.config;
  }

  late final SettingsState settings;
  late final ApiClient api;
  late final BotListState bots;

  /// Loads persisted settings. Called once before runApp so the first frame
  /// already knows whether to show the bot list or send the user to Settings.
  Future<void> boot() async {
    await settings.load();
    notifyListeners();
  }
}

/// The single instance shared by the whole app.
final AppState appState = AppState();
