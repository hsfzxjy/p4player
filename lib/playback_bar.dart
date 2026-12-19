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

  static const _minimumRowWidth = 136.0;

  Widget _seekSlider(BuildContext context) {
    final end = math.max(duration.inMilliseconds, 1);
    return m.Material(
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
          overlayShape: full
              ? null
              : const m.RoundSliderOverlayShape(overlayRadius: 12),
          thumbShape: const m.RoundSliderThumbShape(enabledThumbRadius: 6),
        ),
        child: m.Slider(
          value: position.inMilliseconds.clamp(0, end).toDouble(),
          max: end.toDouble(),
          semanticFormatterCallback: (value) =>
              clockText(Duration(milliseconds: value.round())),
          onChanged: !canSeek
              ? null
              : (value) => onPreview(Duration(milliseconds: value.round())),
          onChangeEnd: !canSeek
              ? null
              : (value) => onSeek(Duration(milliseconds: value.round())),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Reserve seek space and allow for wider labels at large text scales.
    final textScale = MediaQuery.textScalerOf(context);
    final extraLabelWidth = math.max(0.0, textScale.scale(14) - 14) * 8;
    final controlWidth = full ? width : width - 112 - extraLabelWidth;
    final elapsed = clockText(position);
    final time = Text(
      full || width >= 340 ? '$elapsed / ${clockText(duration)}' : elapsed,
      style: AppType.playbackTime,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final row = Row(
      children: [
        actionIcon(
          playing
              ? system.FluentIcons.pause_20_regular
              : system.FluentIcons.play_20_regular,
          'Play / pause',
          () => onAction(PlayerAction.playPause),
        ),
        if (controlWidth >= 340)
          actionIcon(
            system.FluentIcons.rewind_20_regular,
            'Seek backward',
            () => onAction(PlayerAction.backward),
          ),
        if (controlWidth >= 340)
          actionIcon(
            system.FluentIcons.fast_forward_20_regular,
            'Seek forward',
            () => onAction(PlayerAction.forward),
          ),
        if (full || width >= 272) ...[
          const SizedBox(width: 4),
          if (full)
            time
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: width * 0.26),
              child: time,
            ),
        ],
        if (full) const Spacer() else Expanded(child: _seekSlider(context)),
        if (controlWidth >= 435)
          actionIcon(
            volume == 0
                ? system.FluentIcons.speaker_mute_20_regular
                : system.FluentIcons.speaker_2_20_regular,
            'Mute / unmute',
            () => onAction(PlayerAction.mute),
          ),
        if (controlWidth >= 375)
          Button(
            onPressed: () => onRate(rate >= 2 ? 0.75 : rate + 0.25),
            child: Text('${rate.toStringAsFixed(2)}x'),
          ),
        if ((full || width >= 220) && onFavorite != null)
          FavoritePlaybackButton(
            favorite: favorite,
            privateFavorite: privateFavorite,
            onToggle: onFavorite!,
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
    );
    final inset = !full && width < 272 ? 6.0 : 10.0;
    return Container(
      padding: EdgeInsets.fromLTRB(inset, full ? 12 : 5, inset, 7),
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
          if (!full && width >= 492)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 3),
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          if (full) _seekSlider(context),
          if (!full && width < _minimumRowWidth)
            FittedBox(
              child: SizedBox(width: _minimumRowWidth - 12, child: row),
            )
          else
            row,
        ],
      ),
    );
  }
}
