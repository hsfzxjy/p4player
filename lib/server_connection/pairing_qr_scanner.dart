import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'connection_profile.dart';
import 'pairing_qr.dart';

class PairingQrScanner extends StatefulWidget {
  const PairingQrScanner({super.key});

  @override
  State<PairingQrScanner> createState() => _PairingQrScannerState();
}

class _PairingQrScannerState extends State<PairingQrScanner>
    with WidgetsBindingObserver {
  final _camera = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    cameraResolution: const Size(1280, 960),
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_code != null || !_camera.value.hasCameraPermission) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(_camera.start());
    } else if (state == AppLifecycleState.inactive) {
      unawaited(_camera.stop());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_camera.dispose());
    super.dispose();
  }

  String? _code;
  Uri? _origin;
  bool _invalid = false;

  void _detect(BarcodeCapture capture) {
    if (!mounted ||
        _code != null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    for (final barcode in capture.barcodes) {
      final payload = barcode.rawValue;
      if (barcode.format != BarcodeFormat.qrCode || payload == null) continue;
      try {
        final code = PairingQr.decode(payload);
        final origin = DevicePairingCode.parse(code).origin;
        setState(() {
          _code = code;
          _origin = origin;
        });
        return;
      } on FormatException {
        // Do not open links or display content from unrelated QR codes.
      }
    }
    if (!_invalid) setState(() => _invalid = true);
  }

  @override
  Widget build(BuildContext context) => ContentDialog(
    title: Text(_code == null ? 'Scan pairing QR code' : 'Pair this device?'),
    content: _code != null
        ? Text(
            'Connect to the library at $_origin? Only continue if you trust this server.',
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: AspectRatio(
                  aspectRatio: 1.25,
                  child: ClipRect(
                    child: MobileScanner(
                      controller: _camera,
                      onDetect: _detect,
                      fit: BoxFit.contain,
                      tapToFocus: true,
                      errorBuilder: (context, error) => Center(
                        child: Text(
                          error.errorCode ==
                                  MobileScannerErrorCode.permissionDenied
                              ? 'Camera access denied. Allow it in Android settings or paste the one-time code.'
                              : 'Camera unavailable. You can still paste the one-time code.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _invalid
                    ? 'That is not a valid P4Player pairing QR code.'
                    : 'Scan the code shown on the library owner’s device.',
              ),
            ],
          ),
    actions: [
      Button(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      if (_code != null)
        FilledButton(
          key: const ValueKey('server-confirm-scanned-pairing'),
          onPressed: () => Navigator.pop(context, _code),
          child: const Text('Pair'),
        ),
    ],
  );
}
