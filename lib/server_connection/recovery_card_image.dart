import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

const recoveryCardImageWidth = 768;
const recoveryCardImageHeight = 432;

/// Draws the public face only. Account identifiers never enter the picture.
Future<Uint8List> renderRecoveryCardImage() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final border = Paint()..color = const Color(0xff355363);
  final ink = Paint()..color = const Color(0xffeffbfa);
  final muted = const Color(0xffafd2d9);
  final accent = const Color(0xff83e5d1);

  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 768, 432),
    Paint()..color = const Color(0xff122932),
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(20, 20, 728, 392),
      const Radius.circular(26),
    ),
    border
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2,
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(48, 47, 42, 42),
      const Radius.circular(10),
    ),
    Paint()..color = accent,
  );
  final shade = Paint()..color = const Color(0xff163d45);
  canvas.drawArc(
    const Rect.fromLTWH(62, 55, 14, 17),
    3.141592653589793,
    3.141592653589793,
    false,
    shade
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5,
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(59, 65, 20, 14),
      const Radius.circular(3),
    ),
    shade..style = PaintingStyle.fill,
  );
  _label(
    canvas,
    'P4Player',
    const Offset(104, 55),
    21,
    accent,
    FontWeight.w700,
  );
  _label(
    canvas,
    'Recovery Card',
    const Offset(48, 107),
    54,
    ink.color,
    FontWeight.w700,
  );
  _label(
    canvas,
    'Encrypted owner backup',
    const Offset(51, 184),
    24,
    muted,
    FontWeight.w500,
  );

  canvas.drawLine(const Offset(48, 249), const Offset(720, 249), border);
  _label(
    canvas,
    'Keep this original PNG and its passphrase separately.',
    const Offset(48, 277),
    21,
    ink.color,
    FontWeight.w600,
  );
  _label(
    canvas,
    'Restore it from P4Player Settings > Server connection.',
    const Offset(48, 314),
    20,
    muted,
    FontWeight.w400,
  );
  _label(
    canvas,
    'Do not screenshot, edit, or re-encode this file.',
    const Offset(48, 350),
    20,
    muted,
    FontWeight.w400,
  );

  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(
      recoveryCardImageWidth,
      recoveryCardImageHeight,
    );
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

void _label(
  Canvas canvas,
  String text,
  Offset position,
  double size,
  Color color,
  FontWeight weight,
) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(fontSize: size, fontWeight: weight, color: color),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  );
  try {
    painter.layout(maxWidth: recoveryCardImageWidth - position.dx - 48);
    painter.paint(canvas, position);
  } finally {
    painter.dispose();
  }
}
