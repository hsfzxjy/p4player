import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
import 'package:material_ui/material_ui.dart' as m;

import 'buffered_slider_track.dart';
import 'controls.dart';
import 'favorite_playback_button.dart';
import 'playback_cache.dart';
import 'player_chrome.dart';
import 'app_theme.dart';
import 'app_typography.dart';

class PlaybackBar extends StatelessWidget {
  const PlaybackBar({
    super.key,
    required this.width,
    required this.title,
    required this.position,
    required this.duration,
    required this.canSeek,
    required this.buffered,
    required this.playing,
    required this.rate,
    required this.volume,
    required this.favorite,
    this.privateFavorite = false,
    required this.full,
    required this.onAction,
    required this.onRate,
    required this.onFavorite,
    this.onSavePrivate,
    required this.onPreview,
    required this.onSeek,
  });

  final double width, rate, volume;
  final bool privateFavorite;
  final String title;
  final Duration position, duration;
  final bool playing, favorite, full, canSeek;
  final List<BufferedRange> buffered;
  final ValueChanged<PlayerAction> onAction;
  final ValueChanged<double> onRate;
  final VoidCallback? onFavorite, onSavePrivate;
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
              data: m.SliderThemeData(
                trackHeight: 3,
                trackShape: BufferedSliderTrack(buffered, duration),
                activeTrackColor: AppPalette.night.accent,
                inactiveTrackColor: const Color(0xff56616b),
                thumbColor: AppPalette.night.accent,
                overlayColor: MediaQuery.disableAnimationsOf(context)
                    ? Colors.transparent
                    : const Color(0x3083c5ed),
                thumbShape: const m.RoundSliderThumbShape(
                  enabledThumbRadius: 6,
                ),
              ),
              child: m.Slider(
                value: position.inMilliseconds.clamp(0, end).toDouble(),
                max: end.toDouble(),
                semanticFormatterCallback: (value) =>
                    clockText(Duration(milliseconds: value.round())),
                onChanged: !canSeek
                    ? null
                    : (value) =>
                          onPreview(Duration(milliseconds: value.round())),
                onChangeEnd: !canSeek
                    ? null
                    : (value) => onSeek(Duration(milliseconds: value.round())),
              ),
            ),
          ),
          Row(
            children: [
              actionIcon(
                playing
                    ? system.FluentIcons.pause_20_regular
                    : system.FluentIcons.play_20_regular,
                'Play / pause',
                () => onAction(PlayerAction.playPause),
              ),
              if (width >= 340)
                actionIcon(
                  system.FluentIcons.rewind_20_regular,
                  'Seek backward',
                  () => onAction(PlayerAction.backward),
                ),
              if (width >= 340)
                actionIcon(
                  system.FluentIcons.fast_forward_20_regular,
                  'Seek forward',
                  () => onAction(PlayerAction.forward),
                ),
              const SizedBox(width: 4),
              Text(
                '${clockText(position)} / ${clockText(duration)}',
                style: AppType.playbackTime,
              ),
              const Spacer(),
              if (width >= 435)
                actionIcon(
                  volume == 0
                      ? system.FluentIcons.speaker_mute_20_regular
                      : system.FluentIcons.speaker_2_20_regular,
                  'Mute / unmute',
                  () => onAction(PlayerAction.mute),
                ),
              if (width >= 375)
                Button(
                  onPressed: () => onRate(rate >= 2 ? 0.75 : rate + 0.25),
                  child: Text('${rate.toStringAsFixed(2)}x'),
                ),
              if (onFavorite case final toggle?)
                FavoritePlaybackButton(
                  favorite: favorite,
                  privateFavorite: privateFavorite,
                  onToggle: toggle,
                  onSavePrivate: onSavePrivate,
                ),
              actionIcon(
                full
                    ? system.FluentIcons.full_screen_minimize_20_regular
                    : system.FluentIcons.full_screen_maximize_20_regular,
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
