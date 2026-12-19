import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'server_connection/server_connection.dart';
import 'workspace_tab_chrome.dart';

class WorkspaceSyncButton extends StatelessWidget {
  const WorkspaceSyncButton({
    super.key,
    required this.connection,
    required this.onSettings,
  });

  final ServerConnection connection;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: connection,
    builder: (_, _) {
      final status = connection.syncStatus;
      final (icon, label, action) = switch (status) {
        ServerSyncStatus.unbound => (
          system.FluentIcons.cloud_off_20_regular,
          'No server connected. Open settings',
          onSettings,
        ),
        ServerSyncStatus.pending => (
          system.FluentIcons.cloud_arrow_up_20_regular,
          'Local changes to sync. Sync now',
          _sync,
        ),
        ServerSyncStatus.syncing => (
          system.FluentIcons.cloud_sync_20_regular,
          connection.loading ? 'Checking sync status' : 'Syncing favorites',
          null,
        ),
        ServerSyncStatus.synced => (
          system.FluentIcons.cloud_checkmark_20_regular,
          connection.lastSynced == null
              ? 'No pending local changes. Sync now'
              : 'Favorites synced. Sync again',
          _sync,
        ),
        ServerSyncStatus.error => (
          system.FluentIcons.cloud_error_20_regular,
          connection.session.profile?.paused == true
              ? 'Sync paused. Open settings'
              : 'Sync error. Open settings',
          onSettings,
        ),
      };
      return workspaceIcon(
        icon,
        label,
        connection.busy &&
                (status == ServerSyncStatus.pending ||
                    status == ServerSyncStatus.synced)
            ? null
            : action,
        key: const ValueKey('workspace-sync-status'),
        style: compactChromeIconStyle,
      );
    },
  );

  void _sync() => unawaited(connection.sync());
}
