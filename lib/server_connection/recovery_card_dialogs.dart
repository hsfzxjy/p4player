import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'recovery_card.dart';
import 'recovery_card_codec.dart';
import 'recovery_card_image.dart';
import 'server_connection.dart';

Future<void> showRecoveryCardDialog(
  BuildContext context,
  ServerConnection connection, {
  required bool export,
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (context) => _RecoveryCardDialog(server: connection, export: export),
);

class _RecoveryCardDialog extends StatefulWidget {
  const _RecoveryCardDialog({required this.server, required this.export});

  final ServerConnection server;
  final bool export;

  @override
  State<_RecoveryCardDialog> createState() => _RecoveryCardDialogState();
}

class _RecoveryCardDialogState extends State<_RecoveryCardDialog> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  Uint8List? _selectedPng;
  String? _selectedName, _error;
  RecoveryCard? _opened;
  bool _busy = false, _saved = false;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _start() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _error = null;
      _busy = true;
    });
  }

  void _finish() {
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _select() async {
    _start();
    try {
      final source = await FilePicker.pickFile(
        dialogTitle: 'Open a P4Player recovery card',
        type: FileType.custom,
        allowedExtensions: const ['png'],
        windowsOptions: const WindowsOptions(addToRecent: false),
      );
      if (!mounted || source == null) return;
      final size = await source.length();
      if (size != null && size > RecoveryCardCodec.maxImageBytes) {
        throw const FormatException('Recovery image is too large');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in source.readAsByteStream()) {
        if (chunk.length > RecoveryCardCodec.maxImageBytes - bytes.length) {
          throw const FormatException('Recovery image is too large');
        }
        bytes.add(chunk);
      }
      if (!mounted) return;
      setState(() {
        _selectedName = source.name;
        _selectedPng = bytes.takeBytes();
        _password.clear();
      });
    } on FormatException {
      if (mounted) {
        setState(
          () => _error = 'Choose an original PNG no larger than 16 MiB.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Unable to read the selected recovery card.');
      }
    } finally {
      _finish();
    }
  }

  Future<void> _export() async {
    final passphrase = _password.text;
    if (passphrase.runes.length < 12 ||
        passphrase.trim().isEmpty ||
        utf8.encode(passphrase).length > 1024) {
      setState(
        () => _error =
            'Use at least 12 characters and no more than 1024 UTF-8 bytes.',
      );
      return;
    }
    if (passphrase != _confirm.text) {
      setState(() => _error = 'The passphrases do not match.');
      return;
    }
    _start();
    try {
      final image = await renderRecoveryCardImage();
      if (!mounted) return;
      final sealed = await widget.server.exportRecoveryCard(image, passphrase);
      if (!mounted) return;
      if (sealed == null) {
        setState(
          () => _error =
              widget.server.message ?? 'Unable to create the recovery card.',
        );
        return;
      }
      // exportRecoveryCard authenticates the locally sealed copy before returning it.
      final destination = await FilePicker.saveFile(
        fileName: 'P4Player-recovery-card.png',
        mimeType: 'image/png',
        bytes: sealed,
        dialogTitle: 'Save the original recovery card',
        windowsOptions: const WindowsOptions(
          addToRecent: false,
          saveExtensions: ['png'],
        ),
      );
      if (destination == null || !mounted) return;
      // The Windows picker writes the provided bytes; confirm what is on disk.
      // Android SAF reports successful writes but does not always return a file path.
      if (destination.scheme == 'file') {
        final saved = File.fromUri(destination);
        if (await saved.length() != sealed.length ||
            !listEquals(
              await saved
                  .openRead(0, sealed.length + 1)
                  .fold<BytesBuilder>(
                    BytesBuilder(copy: false),
                    (bytes, chunk) => bytes..add(chunk),
                  )
                  .then((bytes) => bytes.takeBytes()),
              sealed,
            )) {
          if (mounted) {
            setState(
              () => _error =
                  'Could not verify the saved file. Do not rely on this copy.',
            );
          }
          return;
        }
      }
      if (!mounted) return;
      setState(() {
        _saved = true;
        _password.clear();
        _confirm.clear();
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Unable to save or verify the recovery card.');
      }
    } finally {
      _finish();
    }
  }

  Future<void> _unlock() async {
    final bytes = _selectedPng;
    final passphrase = _password.text;
    if (bytes == null ||
        passphrase.isEmpty ||
        utf8.encode(passphrase).length > 1024) {
      setState(
        () => _error = 'Choose the original PNG and enter its passphrase.',
      );
      return;
    }
    _start();
    try {
      final opened = await widget.server.readRecoveryCard(bytes, passphrase);
      if (!mounted) return;
      if (opened == null) {
        setState(
          () => _error = 'Could not unlock this card. Check the passphrase and use the original PNG.',
        );
        return;
      }
      setState(() {
        _opened = opened;
        _selectedPng = null;
        _password.clear();
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not unlock this card. Check the passphrase and use the original PNG.',
        );
      }
    } finally {
      _finish();
    }
  }

  Future<void> _restore() async {
    final opened = _opened;
    if (opened == null) return;
    _start();
    try {
      final restored = await widget.server.restoreRecoveryCard(opened);
      if (!mounted) return;
      if (restored) {
        setState(() {
          _opened = null;
          _saved = true;
        });
      } else {
        setState(
          () => _error =
              widget.server.message ?? 'Unable to restore owner access.',
        );
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Unable to restore owner access.');
    } finally {
      _finish();
    }
  }

  Widget _passphrase(
    TextEditingController controller,
    String label,
    String key,
  ) => TextBox(
    key: ValueKey(key),
    controller: controller,
    enabled: !_busy,
    placeholder: label,
    obscureText: true,
    autocorrect: false,
    enableSuggestions: false,
    keyboardType: TextInputType.visiblePassword,
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: ContentDialog(
      title: Text(
        widget.export ? 'Export recovery card' : 'Restore recovery card',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_saved)
              Text(
                widget.export
                    ? 'Recovery card saved. Keep the original PNG: screenshots and edited copies will not work. Store its passphrase separately.'
                    : 'Owner access restored on this device. Existing devices were not revoked.',
              )
            else if (widget.export) ...[
              const Text(
                'Save an encrypted owner backup as a PNG. Choose a long, unique passphrase and keep it separately from the original file.',
              ),
              const SizedBox(height: 12),
              _passphrase(
                _password,
                'Passphrase (at least 12 characters)',
                'recovery-password',
              ),
              const SizedBox(height: 8),
              _passphrase(_confirm, 'Confirm passphrase', 'recovery-confirm'),
            ] else if (_opened case final opened?) ...[
              const Text(
                'This card was unlocked locally. Verify the library before going online. P4Player may contact trusted library members to locate its current writer.',
              ),
              const SizedBox(height: 12),
              const Text('Writer on card'),
              SelectableText(
                opened.origin.toString(),
                key: const ValueKey('recovery-origin'),
              ),
              const SizedBox(height: 8),
              const Text('Tenant ID'),
              SelectableText(
                opened.tenantId,
                key: const ValueKey('recovery-tenant'),
              ),
              const SizedBox(height: 8),
              const Text(
                'This adds owner access for this device. It does not revoke existing devices.',
              ),
            ] else ...[
              const Text(
                'Choose the original encrypted PNG. The app unlocks it here before contacting any server.',
              ),
              const SizedBox(height: 12),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Button(
                  key: const ValueKey('recovery-pick-file'),
                  onPressed: _busy ? null : _select,
                  child: const Text('Choose PNG'),
                ),
              ),
              if (_selectedName case final name?) ...[
                const SizedBox(height: 8),
                Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
              ],
              const SizedBox(height: 8),
              _passphrase(_password, 'Card passphrase', 'recovery-password'),
            ],
            if (_busy) ...[const SizedBox(height: 12), const ProgressBar()],
            if (_error case final error?) ...[
              const SizedBox(height: 8),
              Text(
                error,
                key: const ValueKey('recovery-error'),
                style: TextStyle(color: Colors.red),
              ),
            ],
          ],
        ),
      ),
      actions: [
        Button(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(_saved ? 'Done' : 'Cancel'),
        ),
        if (!_saved)
          FilledButton(
            key: ValueKey(
              widget.export
                  ? 'recovery-save'
                  : _opened != null
                  ? 'recovery-restore'
                  : 'recovery-unlock',
            ),
            onPressed: _busy
                ? null
                : widget.export
                ? _export
                : _opened != null
                ? _restore
                : _selectedPng == null
                ? null
                : _unlock,
            child: Text(
              widget.export
                  ? 'Save PNG'
                  : _opened != null
                  ? 'Restore owner access'
                  : 'Unlock card',
            ),
          ),
      ],
    ),
  );
}
