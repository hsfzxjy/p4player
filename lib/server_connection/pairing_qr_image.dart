import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:qr/qr.dart';

class PairingQrImage extends StatelessWidget {
  PairingQrImage({super.key, required String payload})
    : _image = QrImage(
        QrCode(
          payload: QrPayload.fromString(payload),
          errorCorrectLevel: QrErrorCorrectLevel.medium,
        ),
      );

  final QrImage _image;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'One-time device pairing QR code',
    image: true,
    child: AspectRatio(
      aspectRatio: 1,
      child: CustomPaint(painter: _PairingQrPainter(_image)),
    ),
  );
}

class _PairingQrPainter extends CustomPainter {
  const _PairingQrPainter(this.image);

  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    final unit = side / (image.moduleCount + 8);
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final path = Path();
    for (var row = 0; row < image.moduleCount; row++) {
      for (var col = 0; col < image.moduleCount; col++) {
        if (image.isDark(row, col)) {
          path.addRect(
            Rect.fromLTWH((col + 4) * unit, (row + 4) * unit, unit, unit),
          );
        }
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.black
        ..isAntiAlias = false,
    );
  }

  @override
  bool shouldRepaint(_PairingQrPainter oldDelegate) =>
      oldDelegate.image != image;
}
