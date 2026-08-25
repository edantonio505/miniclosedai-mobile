import 'dart:async';

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../state/bot_list_state.dart';
import '../widgets/bot_card.dart';
import '../widgets/error_view.dart';
import 'chat_screen.dart';
import 'network_screen.dart';
import 'settings_screen.dart';

/// The home screen: every bot on the configured server.
///
/// Bots are created and configured in MiniClosedAI's web UI — this app only
/// interacts with them. Tapping one opens the conversation with whatever model,
/// prompt and voice the Bots page saved for it.
class BotListScreen extends StatefulWidget {
  const BotListScreen({super.key});

  @override
  State<BotListScreen> createState() => _BotListScreenState();
}

class _BotListScreenState extends State<BotListScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    await appState.bots.refresh();
    // Capability probe rides along with the first load so the chat screen
    // already knows whether to offer voice.
    await appState.bots.probeCapabilities();
    // Deliberately NOT awaited: this one is slow (the gateway fans out to
    // every backend) and nothing on screen waits for it. It only decides
    // whether a chat screen offers the camera button.
    unawaited(appState.bots.probeModelCatalog());
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
    );
    if (!mounted) return;
    // The server may have changed while we were away.
    await _load();
  }

  void _openNetwork() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const NetworkScreen()),
    );
  }

  void _openBot(Bot bot) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ChatScreen(bot: bot)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState.bots,
      builder: (context, _) {
        final state = appState.bots;
        return Scaffold(
          appBar: AppBar(
            title: Text(state.instance?.displayName ?? 'MiniClosedAI'),
            actions: [
              IconButton(
                icon: const Icon(Icons.hub_outlined),
                tooltip: 'Network',
                onPressed: _openNetwork,
              ),
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'Refresh',
                onPressed: state.loading ? null : _load,
              ),
              IconButton(
                icon: const Icon(Icons.settings_outlined),
                tooltip: 'Settings',
                onPressed: _openSettings,
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: _load,
            child: _body(state),
          ),
        );
      },
    );
  }

  Widget _body(BotListState state) {
    if (state.loading && state.bots.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (state.error != null && state.bots.isEmpty) {
      // Wrapped in a scroll view so pull-to-refresh still works on the error
      // state — otherwise the only way out is the settings button.
      return ListView(
        children: [
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.7,
            child: ErrorView(
              message: state.error!,
              onRetry: _load,
              onOpenSettings: _openSettings,
            ),
          ),
        ],
      );
    }

    if (state.bots.isEmpty) {
      return ListView(
        children: [
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.7,
            child: EmptyView(
              title: 'No bots yet',
              message:
                  'Create a bot in the MiniClosedAI web UI and it will show up '
                  'here.',
              action: OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh),
                label: const Text('Refresh'),
              ),
            ),
          ),
        ],
      );
    }

    final bots = state.bots;
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: bots.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, i) {
        final bot = bots[i];
        return BotCard(bot: bot, onTap: () => _openBot(bot));
      },
    );
  }
}
