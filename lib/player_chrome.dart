import 'package:fluent_ui/fluent_ui.dart';

const background = Color(0xff111418);
const surface = Color(0xff1a1f25);
const separator = Color(0xff313840);
const accent = Color(0xff83c5ed);
const muted = Color(0xffa4afbc);

Widget actionIcon(IconData icon, String label, VoidCallback onPressed) =>
    Tooltip(
      message: label,
      child: IconButton(onPressed: onPressed, icon: Icon(icon, size: 20)),
    );

String clockText(Duration value) {
  final seconds = (value.inSeconds % 60).toString().padLeft(2, '0');
  final minutes = (value.inMinutes % 60).toString().padLeft(2, '0');
  return value.inHours > 0
      ? '${value.inHours}:$minutes:$seconds'
      : '$minutes:$seconds';
}
