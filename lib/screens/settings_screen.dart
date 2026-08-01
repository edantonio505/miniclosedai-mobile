import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../widgets/connection_test_card.dart';

/// Where the app is pointed at a server.
///
/// This is the first screen after installing the APK, and until it is filled in
/// nothing else in the app can do anything — so it errs toward explaining
/// itself rather than being minimal.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.isFirstRun = false});

  /// On first run there is nothing to go back to, so the back button and the
  /// "saved" snackbar-and-pop behaviour are suppressed.
  final bool isFirstRun;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _token;
  late final TextEditingController _stun;
  late final TextEditingController _turnUrl;
  late final TextEditingController _turnUser;
  late final TextEditingController _turnCred;

  late String _scheme;
  late bool _allowBadCert;
  bool _showToken = false;

  @override
  void initState() {
    super.initState();
    final c = appState.settings.config;
    _host = TextEditingController(text: c.host);
    _port = TextEditingController(text: c.port.toString());
    _token = TextEditingController(text: c.token ?? '');
    _stun = TextEditingController(text: c.stunUrl ?? '');
    _turnUrl = TextEditingController(text: c.turnUrl ?? '');
    _turnUser = TextEditingController(text: c.turnUsername ?? '');
    _turnCred = TextEditingController(text: c.turnCredential ?? '');
    _scheme = c.scheme;
    _allowBadCert = c.allowBadCert;
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _token.dispose();
    _stun.dispose();
    _turnUrl.dispose();
    _turnUser.dispose();
    _turnCred.dispose();
    super.dispose();
  }

  /// Builds a config from the current field values, absorbing whatever form the
  /// user pasted the address in.
  ServerConfig _draft() {
    return ServerConfig.sanitize(
      base: appState.settings.config
          .copyWith(scheme: _scheme, allowBadCert: _allowBadCert),
      rawHost: _host.text,
      rawPort: _port.text,
      rawToken: _token.text,
      rawStun: _stun.text,
      rawTurnUrl: _turnUrl.text,
      rawTurnUsername: _turnUser.text,
      rawTurnCredential: _turnCred.text,
    );
  }

  /// Reflects sanitisation back into the fields so the user can see that
  /// pasting `https://host:8095/` did the right thing.
  void _applyToFields(ServerConfig c) {
    _host.text = c.host;
    _port.text = c.port.toString();
    _stun.text = c.stunUrl ?? '';
    setState(() => _scheme = c.scheme);
  }

  Future<ServerConfig> _save() async {
    final draft = _draft();
    final previous = appState.settings.config;
    await appState.settings.save(draft);
    // The save is async, so this screen can be gone by now — popping Settings
    // while it runs disposes the controllers, and _applyToFields would then
    // throw "A TextEditingController was used after being disposed". Callers
    // check `mounted` after _save() returns, which is too late to help here.
    if (!mounted) return draft;
    _applyToFields(draft);
    // Pointing at a different server invalidates the cached bot list; leaving
    // the old server's bots on screen would be actively misleading.
    if (previous.baseUrl != draft.baseUrl) {
      appState.bots.reset();
    }
    return draft;
  }

  Future<void> _saveAndClose() async {
    final draft = await _save();
    if (!mounted) return;
    if (widget.isFirstRun) {
      // _Root swaps to the bot list on its own once a host exists.
      if (!draft.isConfigured) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Enter your server address first.')),
        );
      }
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Saved.')),
    );
    Navigator.of(context).maybePop();
  }

  Future<void> _test() async {
    // Always save first, so what gets tested is exactly what the app will use.
    final draft = await _save();
    if (!draft.isConfigured) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a host first.')),
      );
      return;
    }
    await appState.settings.testConnection(appState.api);
  }

  /// True when TURN is half-filled — configured enough to look intentional,
  /// but not enough to allocate a relay.
  bool _turnIncomplete() {
    final filled = [_turnUrl.text, _turnUser.text, _turnCred.text]
        .where((v) => v.trim().isNotEmpty)
        .length;
    return filled > 0 && filled < 3;
  }

  Future<void> _deepCheck() async {
    await _save();
    await appState.settings.deepCheck(appState.api);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isFirstRun ? 'Connect to MiniClosedAI' : 'Settings'),
        automaticallyImplyLeading: !widget.isFirstRun,
      ),
      body: ListenableBuilder(
        listenable: appState.settings,
        builder: (context, _) {
          final settings = appState.settings;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
            children: [
              if (widget.isFirstRun) ...[
                Text(
                  'Enter the address of the machine running MiniClosedAI. '
                  'It needs to be reachable from this phone — usually that '
                  'means both are on the same network.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 20),
              ],

              _SectionLabel('Server'),
              const SizedBox(height: 10),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'https', label: Text('https')),
                  ButtonSegment(value: 'http', label: Text('http')),
                ],
                selected: {_scheme},
                onSelectionChanged: (s) => setState(() => _scheme = s.first),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _host,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Host or IP address',
                  hintText: '192.168.0.5',
                  prefixIcon: Icon(Icons.dns_outlined),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _port,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: 'Port',
                  hintText: '8095',
                  prefixIcon: Icon(Icons.numbers),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              _UrlPreview(url: _draft().baseUrl),

              const SizedBox(height: 28),
              _SectionLabel('Authentication'),
              const SizedBox(height: 6),
              Text(
                'Optional. MiniClosedAI only enforces auth if you enabled it, '
                'and even then unauthenticated requests still work — they are '
                'just logged as connections needing attention.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _token,
                obscureText: !_showToken,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'API token',
                  prefixIcon: const Icon(Icons.key_outlined),
                  suffixIcon: IconButton(
                    icon: Icon(_showToken
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined),
                    onPressed: () => setState(() => _showToken = !_showToken),
                    tooltip: _showToken ? 'Hide token' : 'Show token',
                  ),
                ),
              ),

              const SizedBox(height: 28),
              _SectionLabel('Security'),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _allowBadCert,
                onChanged: (v) => setState(() => _allowBadCert = v),
                title: const Text('Allow self-signed certificates'),
                subtitle: const Text(
                  'Required for the default MiniClosedAI dev certificate. The '
                  'exception applies only to the server configured above.',
                ),
              ),

              const SizedBox(height: 20),
              _SectionLabel('Advanced'),
              const SizedBox(height: 10),
              TextField(
                controller: _stun,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'STUN server (calls)',
                  hintText: ServerConfig.defaultStunUrl,
                  prefixIcon: Icon(Icons.travel_explore_outlined),
                  helperText: 'Leave blank on a LAN with no internet access — '
                      'it saves a few seconds when placing a call.',
                  helperMaxLines: 3,
                ),
              ),

              const SizedBox(height: 20),
              _SectionLabel('TURN relay (calls off WiFi)'),
              const SizedBox(height: 6),
              Text(
                'Only needed to call a bot when this phone is not on the same '
                'network as the voice server. On mobile data the phone is '
                'behind carrier NAT and usually cannot reach the voice server '
                'directly; a TURN relay gives it a public address that always '
                'works. Leave blank for calls on WiFi.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _turnUrl,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'TURN server',
                  hintText: 'turn:relay.example.com:3478',
                  prefixIcon: Icon(Icons.swap_calls),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _turnUser,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'TURN username',
                  prefixIcon: Icon(Icons.person_outline),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _turnCred,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'TURN password',
                  prefixIcon: Icon(Icons.password_outlined),
                ),
                onChanged: (_) => setState(() {}),
              ),
              if (_turnIncomplete()) ...[
                const SizedBox(height: 8),
                Text(
                  'All three TURN fields are required together — with any of '
                  'them blank the relay is ignored.',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.error),
                ),
              ],

              const SizedBox(height: 28),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: settings.testing ? null : _test,
                      icon: settings.testing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.network_check),
                      label: Text(
                          settings.testing ? 'Testing…' : 'Test connection'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: settings.testing ? null : _saveAndClose,
                      icon: const Icon(Icons.save_outlined),
                      label: Text(widget.isFirstRun ? 'Save' : 'Save & close'),
                    ),
                  ),
                ],
              ),

              if (settings.report != null) ...[
                const SizedBox(height: 20),
                ConnectionTestCard(report: settings.report!),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: settings.testing ? null : _deepCheck,
                    icon: const Icon(Icons.fingerprint, size: 18),
                    label: const Text('Deep check (verify it is MiniClosedAI)'),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
            letterSpacing: 1.2,
            fontWeight: FontWeight.w700,
          ),
    );
  }
}

/// Shows exactly what base URL the current fields produce. Cheap to render and
/// it makes paste-sanitisation visible instead of surprising.
class _UrlPreview extends StatelessWidget {
  const _UrlPreview({required this.url});
  final String url;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(Icons.link,
            size: 16, color: theme.colorScheme.onSurface.withOpacity(0.6)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            url.endsWith('://:8095') || url.contains('://:')
                ? 'Enter a host to see the full address'
                : url,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
              color: theme.colorScheme.onSurface.withOpacity(0.75),
            ),
          ),
        ),
      ],
    );
  }
}
