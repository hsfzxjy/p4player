import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import 'server_connection.dart';

class ConnectionSettings extends StatefulWidget {
  const ConnectionSettings({super.key, required this.connection});
  final ServerConnection connection;

  @override
  State<ConnectionSettings> createState() => _ConnectionSettingsState();
}

class _ConnectionSettingsState extends State<ConnectionSettings> {
  final origin = TextEditingController();
  final invitation = TextEditingController();
  final pairing = TextEditingController();

  @override
  void dispose() {
    origin.dispose();
    invitation.dispose();
    pairing.dispose();
    super.dispose();
  }

  Future<void> shareCode() async {
    final code = await widget.connection.pairingCode();
    if (code == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => ContentDialog(
        title: const Text('Pair another device'),
        content: const Text(
          'Copy this one-time code to the other device’s Server connection settings. '
          'Anyone with the code can pair until it is used or expires.',
        ),
        actions: [
          Button(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: code));
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Copy one-time code'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.connection,
    builder: (context, _) {
      final server = widget.connection;
      final muted = AppPalette.of(context).muted;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (server.loading)
            const ProgressBar()
          else if (!server.hasProfile) ...[
            const Text('Create a library on your own P4Player server.'),
            const SizedBox(height: 8),
            TextBox(
              key: const ValueKey('server-origin'),
              controller: origin,
              placeholder: 'https://server.example',
              keyboardType: TextInputType.url,
              autocorrect: false,
              enabled: !server.busy,
            ),
            const SizedBox(height: 6),
            TextBox(
              key: const ValueKey('server-invitation'),
              controller: invitation,
              placeholder: 'Operator invitation',
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              enabled: !server.busy,
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: Button(
                key: const ValueKey('server-create'),
                onPressed: server.busy
                    ? null
                    : () async {
                        if (await server.create(origin.text, invitation.text) &&
                            mounted) {
                          invitation.clear();
                        }
                      },
                child: const Text('Create library'),
              ),
            ),
            const SizedBox(height: 12),
            const Divider(size: 1),
            const SizedBox(height: 10),
            const Text(
              'Pair with an existing library using a code from its owner.',
            ),
            const SizedBox(height: 8),
            TextBox(
              key: const ValueKey('server-pairing-code'),
              controller: pairing,
              placeholder: 'One-time pairing code',
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              enabled: !server.busy,
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: Button(
                key: const ValueKey('server-pair'),
                onPressed: server.busy
                    ? null
                    : () async {
                        if (await server.pair(pairing.text) && mounted) {
                          pairing.clear();
                        }
                      },
                child: const Text('Pair this device'),
              ),
            ),
          ] else ...[
            Text(
              server.connected
                  ? 'Paired with ${server.origin}'
                  : 'Server connection paused',
              key: const ValueKey('server-connection-status'),
            ),
            const SizedBox(height: 6),
            Text(
              'Only shareable metadata is synced. Local videos and thumbnails stay here.',
              style: TextStyle(color: muted),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (server.connected)
                  FilledButton(
                    key: const ValueKey('server-sync'),
                    onPressed: server.busy ? null : server.sync,
                    child: const Text('Sync favorites'),
                  ),
                Button(
                  onPressed: server.busy
                      ? null
                      : () => server.setPaused(server.connected),
                  child: Text(server.connected ? 'Pause' : 'Resume'),
                ),
                if (server.isOwner && server.connected)
                  Button(
                    key: const ValueKey('server-copy-pairing'),
                    onPressed: server.busy ? null : shareCode,
                    child: const Text('Pair another device'),
                  ),
              ],
            ),
            if (!server.connected) ...[
              const SizedBox(height: 8),
              const Text(
                'To re-pair this library, use a fresh code from its owner. Previous queued changes stay on this device.',
              ),
              const SizedBox(height: 6),
              TextBox(
                key: const ValueKey('server-pairing-code'),
                controller: pairing,
                placeholder: 'One-time pairing code',
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enabled: !server.busy,
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: Button(
                  key: const ValueKey('server-pair'),
                  onPressed: server.busy
                      ? null
                      : () async {
                          if (await server.pair(pairing.text) && mounted) {
                            pairing.clear();
                          }
                        },
                  child: const Text('Re-pair this device'),
                ),
              ),
            ],
            if (server.lastSynced case final last?)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Last synced: ${last.toLocal().toString().substring(0, 16)}',
                ),
              ),
            if (server.pending > 0) Text('${server.pending} changes queued'),
          ],
          if (server.busy)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: ProgressBar(),
            ),
          if (server.message case final message?)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                message,
                key: const ValueKey('server-message'),
                style: TextStyle(
                  color: server.hasError ? AppPalette.of(context).error : muted,
                ),
              ),
            ),
        ],
      );
    },
  );
}
