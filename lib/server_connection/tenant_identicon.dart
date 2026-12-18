import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:fluent_ui/fluent_ui.dart';

typedef _Pattern = ({int cells, Color ink});

class TenantIdenticon extends StatelessWidget {
  TenantIdenticon(String tenantId, {super.key}) : pattern = _generate(tenantId);

  final ({int cells, Color ink}) pattern;

  static const _inks = <Color>[
    Color(0xffa43e57),
    Color(0xffb34532),
    Color(0xffa85a20),
    Color(0xff926618),
    Color(0xff657721),
    Color(0xff377a39),
    Color(0xff18765a),
    Color(0xff18777a),
    Color(0xff286f9f),
    Color(0xff3f61a5),
    Color(0xff5655aa),
    Color(0xff6d4da3),
    Color(0xff864a94),
    Color(0xffa1427b),
    Color(0xff6a547a),
    Color(0xff536c83),
  ];

  static _Pattern _generate(String tenantId) {
    final digest = sha256
        .convert(utf8.encode('p4player.tenant-identicon.v1\x00$tenantId'))
        .bytes;
    // Rank the 15 independent cells, with an explicit index tie-break.
    // Taking 6–9 keeps even unusual inputs from making a nearly blank tile.
    final ranked = List.generate(15, (index) => index)
      ..sort((a, b) {
        final score = digest[a + 2].compareTo(digest[b + 2]);
        return score == 0 ? a.compareTo(b) : score;
      });
    var cells = 0;
    for (final index in ranked.take(6 + (digest[1] & 3))) {
      cells |= 1 << index;
    }
    return (cells: cells, ink: _inks[digest[0] & 15]);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: 'Tenant identicon',
    child: CustomPaint(
      size: const Size.square(49),
      painter: _IdenticonPainter(pattern),
    ),
  );
}

class _IdenticonPainter extends CustomPainter {
  const _IdenticonPainter(this.pattern);

  final ({int cells, Color ink}) pattern;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..isAntiAlias = false;
    canvas.drawRect(Offset.zero & size, paint..color = const Color(0xfff0f3f6));
    paint.color = pattern.ink;
    final unit = math.min(size.width, size.height) / 7;
    for (var y = 0; y < 5; y++) {
      for (var x = 0; x < 5; x++) {
        final index = y * 3 + (x <= 2 ? x : 4 - x);
        if ((pattern.cells & (1 << index)) != 0) {
          canvas.drawRect(
            Rect.fromLTWH((x + 1) * unit, (y + 1) * unit, unit, unit),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_IdenticonPainter oldDelegate) =>
      oldDelegate.pattern != pattern;
}
