import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../app_typography.dart';
import 'pairing_qr.dart';
import 'pairing_qr_image.dart';
import 'pairing_qr_scanner.dart';
import 'recovery_card_dialogs.dart';
import 'server_connection.dart';
import 'tenant_identicon.dart';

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
    final qr = PairingQr.encode(code);
    await showDialog<void>(
      context: context,
      builder: (context) => ContentDialog(
        title: const Text('Pair another device'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (qr != null) ...[
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: PairingQrImage(
                    key: const ValueKey('server-pairing-qr'),
                    payload: qr,
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            Text(
              qr == null
                  ? 'This pairing code is too large for a single QR code. Copy it to the other device instead.'
                  : 'Scan with P4Player on Android, or copy the code to pair manually.',
            ),
            const SizedBox(height: 8),
            const Text(
              'Anyone with this code can pair until it is used or expires.',
            ),
          ],
        ),
        actions: [
          Button(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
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

  Future<void> scanCode() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final code = await showDialog<String>(
      context: context,
      builder: (context) => const PairingQrScanner(),
    );
    if (!mounted || code == null) return;
    pairing.text = code;
    if (await widget.connection.pair(code) && mounted) pairing.clear();
  }

  Future<void> removeServer() async {
    final server = widget.connection;
    final address = server.origin;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ContentDialog(
        title: const Text('Remove server?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (address != null) ...[
                Text(address.toString()),
                const SizedBox(height: 8),
              ],
              const Text(
                'Remove the connection from this device only. Local favorites and server data stay intact. Server-only favorites will no longer appear here.',
              ),
              if (server.pending > 0) ...[
                const SizedBox(height: 8),
                const Text(
                  'Queued changes will not be sent to a new connection.',
                ),
              ],
              if (server.isOwner) ...[
                const SizedBox(height: 8),
                const Text(
                  'Your owner credentials will be removed from this device. Export a recovery card first if you may want to recover this library.',
                ),
              ],
            ],
          ),
        ),
        actions: [
          Button(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          Button(
            key: const ValueKey('server-confirm-remove'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove server'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    if (await server.removeServer() && mounted) {
      origin.text = address?.toString() ?? '';
      invitation.clear();
      pairing.clear();
    }
  }

  Widget pairingActions(ServerConnection server, {required bool repairing}) =>
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          Button(
            key: const ValueKey('server-pair'),
            onPressed: server.busy
                ? null
                : () async {
                    if (await server.pair(pairing.text) && mounted) {
                      pairing.clear();
                    }
                  },
            child: Text(repairing ? 'Re-pair this device' : 'Pair this device'),
          ),
          if (Platform.isAndroid)
            Button(
              key: const ValueKey('server-scan-pairing'),
              onPressed: server.busy ? null : scanCode,
              child: const Text('Scan pairing QR code'),
            ),
        ],
      );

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
            if (!AppType.windows)
              const Text('Create a library on your own P4Player server.'),
            if (!AppType.windows) const SizedBox(height: 8),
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
            if (!AppType.windows) ...[
              const Text(
                'Pair with an existing library using a code from its owner.',
              ),
              const SizedBox(height: 8),
            ],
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
            pairingActions(server, repairing: false),
            const SizedBox(height: 12),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Button(
                key: const ValueKey('server-import-recovery-card'),
                onPressed: server.busy
                    ? null
                    : () => showRecoveryCardDialog(
                        context,
                        server,
                        export: false,
                      ),
                child: const Text('Restore recovery card'),
              ),
            ),
          ] else ...[
            Text(
              server.connected
                  ? 'Paired with ${server.origin}'
                  : 'Server connection paused',
              key: const ValueKey('server-connection-status'),
            ),
            if (server.tenantId case final id?) ...[
              const SizedBox(height: 8),
              Text('Tenant ID', style: TextStyle(color: muted)),
              Row(
                children: [
                  TenantIdenticon(id),
                  const SizedBox(width: 8),
                  Expanded(child: SelectableText(id)),
                  const SizedBox(width: 8),
                  Button(
                    onPressed: () => Clipboard.setData(ClipboardData(text: id)),
                    child: const Text('Copy ID'),
                  ),
                ],
              ),
            ],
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
                if (server.isOwner)
                  Button(
                    key: const ValueKey('server-export-recovery-card'),
                    onPressed: server.busy
                        ? null
                        : () => showRecoveryCardDialog(
                            context,
                            server,
                            export: true,
                          ),
                    child: const Text('Export recovery card'),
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
              pairingActions(server, repairing: true),
            ],
            if (server.lastSynced case final last?)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Last synced: ${last.toLocal().toString().substring(0, 16)}',
                ),
              ),
            if (server.pending > 0) Text('${server.pending} changes queued'),
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Button(
                key: const ValueKey('server-remove'),
                onPressed: server.busy ? null : removeServer,
                child: const Text('Remove server'),
              ),
            ),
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
