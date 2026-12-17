import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:material_ui/material_ui.dart' as m;

import 'controls.dart';
import 'player_chrome.dart';

class PlaybackBar extends StatelessWidget {
  const PlaybackBar({
    super.key,
    required this.width,
    required this.title,
    required this.position,
    required this.duration,
    required this.playing,
    required this.rate,
    required this.volume,
    required this.favorite,
    required this.full,
    required this.onAction,
    required this.onRate,
    required this.onFavorite,
    required this.onPreview,
    required this.onSeek,
  });

  final double width, rate, volume;
  final String title;
  final Duration position, duration;
  final bool playing, favorite, full;
  final ValueChanged<PlayerAction> onAction;
  final ValueChanged<double> onRate;
  final VoidCallback onFavorite;
  final ValueChanged<Duration> onPreview, onSeek;

  @override
  Widget build(BuildContext context) {
    final end = math.max(duration.inMilliseconds, 1);
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 7),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0xed000000)],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (width >= 492)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 3),
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          m.Material(
            color: const Color(0x00000000),
            child: m.SliderTheme(
              data: const m.SliderThemeData(
                trackHeight: 3,
                activeTrackColor: accent,
                inactiveTrackColor: Color(0xff56616b),
                thumbColor: accent,
                overlayColor: Color(0x3083c5ed),
                thumbShape: m.RoundSliderThumbShape(enabledThumbRadius: 6),
              ),
              child: m.Slider(
                value: position.inMilliseconds.clamp(0, end).toDouble(),
                max: end.toDouble(),
                semanticFormatterCallback: (value) =>
                    clockText(Duration(milliseconds: value.round())),
                onChanged: duration == Duration.zero
                    ? null
                    : (value) =>
                          onPreview(Duration(milliseconds: value.round())),
                onChangeEnd: duration == Duration.zero
                    ? null
                    : (value) => onSeek(Duration(milliseconds: value.round())),
              ),
            ),
          ),
          Row(
            children: [
              actionIcon(
                playing ? m.Icons.pause : m.Icons.play_arrow,
                'Play / pause',
                () => onAction(PlayerAction.playPause),
              ),
              if (width >= 340)
                actionIcon(
                  m.Icons.fast_rewind,
                  'Seek backward',
                  () => onAction(PlayerAction.backward),
                ),
              if (width >= 340)
                actionIcon(
                  m.Icons.fast_forward,
                  'Seek forward',
                  () => onAction(PlayerAction.forward),
                ),
              const SizedBox(width: 4),
              Text(
                '${clockText(position)} / ${clockText(duration)}',
                style: const TextStyle(fontSize: 12),
              ),
              const Spacer(),
              if (width >= 435)
                actionIcon(
                  volume == 0 ? m.Icons.volume_off : m.Icons.volume_up,
                  'Mute / unmute',
                  () => onAction(PlayerAction.mute),
                ),
              if (width >= 375)
                Button(
                  onPressed: () => onRate(rate >= 2 ? 0.75 : rate + 0.25),
                  child: Text('${rate.toStringAsFixed(2)}x'),
                ),
              actionIcon(
                favorite ? m.Icons.star : m.Icons.star_outline,
                'Toggle favorite',
                onFavorite,
              ),
              actionIcon(
                full ? m.Icons.fullscreen_exit : m.Icons.fullscreen,
                'Fullscreen',
                () => onAction(PlayerAction.fullscreen),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
