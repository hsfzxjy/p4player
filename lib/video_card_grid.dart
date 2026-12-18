import 'dart:io';
import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'app_theme.dart';
import 'player_chrome.dart';
import 'video_details.dart';

class VideoCardGrid extends StatefulWidget {
  const VideoCardGrid({
    super.key,
    required this.items,
    required this.onOpen,
    this.onRemove,
    this.onDetails,
  });
  final List<VideoRecord> items;
  final ValueChanged<VideoRecord> onOpen;
  final ValueChanged<VideoRecord>? onRemove, onDetails;

  @override
  State<VideoCardGrid> createState() => _VideoCardGridState();
}

class _VideoCardGridState extends State<VideoCardGrid> {
  static const pageSize = 12;
  final scroll = ScrollController();
  int page = 0;

  @override
  void didUpdateWidget(covariant VideoCardGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.items.length != oldWidget.items.length) {
      page = math.min(page, math.max(0, (widget.items.length - 1) ~/ pageSize));
    }
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void step(int delta) {
    setState(() => page += delta);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final total = (widget.items.length + pageSize - 1) ~/ pageSize;
    if (total == 0) return const SizedBox.shrink();
    final list = widget.items.skip(page * pageSize).take(pageSize).toList();
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, size) {
              final columns = (size.maxWidth / 145).floor().clamp(1, 6);
              final width = (size.maxWidth - 20 - 10 * (columns - 1)) / columns;
              return GridView.builder(
                controller: scroll,
                padding: const EdgeInsets.all(10),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  mainAxisExtent: math.max(72, width * 9 / 16) + 52,
                ),
                itemCount: list.length,
                itemBuilder: (_, i) => _VideoCard(
                  video: list[i],
                  thumbnailHeight: math.max(72, width * 9 / 16),
                  onOpen: () => widget.onOpen(list[i]),
                  onDetails: widget.onDetails == null
                      ? null
                      : () => widget.onDetails!(list[i]),
                  onRemove: widget.onRemove == null
                      ? null
                      : () => widget.onRemove!(list[i]),
                ),
              );
            },
          ),
        ),
        if (total > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  onPressed: page > 0 ? () => step(-1) : null,
                  icon: const Icon(
                    system.FluentIcons.chevron_left_20_regular,
                    semanticLabel: 'Previous page',
                  ),
                ),
                Text('${page + 1} / $total'),
                IconButton(
                  onPressed: page + 1 < total ? () => step(1) : null,
                  icon: const Icon(
                    system.FluentIcons.chevron_right_20_regular,
                    semanticLabel: 'Next page',
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _VideoCard extends StatelessWidget {
  const _VideoCard({
    required this.video,
    required this.thumbnailHeight,
    required this.onOpen,
    this.onRemove,
    this.onDetails,
  });
  final VideoRecord video;
  final double thumbnailHeight;
  final VoidCallback onOpen;
  final VoidCallback? onRemove, onDetails;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final radius = BorderRadius.circular(onDetails == null ? 0 : 8);
    final placeholder = Center(
      child: Icon(
        system.FluentIcons.video_clip_20_regular,
        color: AppPalette.of(context).muted,
        size: 30,
      ),
    );
    Widget picture() {
      if (video.thumbnailFile case final path?) {
        return Image.file(
          File(path),
          fit: BoxFit.cover,
          width: double.infinity,
          cacheWidth: 480,
          errorBuilder: (_, _, _) => placeholder,
        );
      }
      if (video.details.thumbnail case final uri?) {
        return Image.network(
          uri.toString(),
          fit: BoxFit.cover,
          width: double.infinity,
          cacheWidth: 480,
          errorBuilder: (_, _, _) => placeholder,
        );
      }
      return placeholder;
    }

    final details = video.details;
    final badge = [
      if (details.width != null && details.height != null)
        '${details.width}×${details.height}',
      if (details.duration case final duration?) clockText(duration),
    ].join(' · ');
    return Stack(
      children: [
        Positioned.fill(
          child: HoverButton(
            onPressed: onOpen,
            cursor: SystemMouseCursors.click,
            builder: (_, state) => DecoratedBox(
              decoration: BoxDecoration(
                color: state.isHovered
                    ? (onDetails == null
                          ? palette.chrome
                          : palette.addressFocused)
                    : AppPalette.of(context).surface,
                border: Border.all(color: AppPalette.of(context).separator),
                borderRadius: radius,
              ),
              child: ClipRRect(
                borderRadius: radius,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: thumbnailHeight,
                      child: ColoredBox(
                        color: AppPalette.of(context).background,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            picture(),
                            if (badge.isNotEmpty)
                              Positioned(
                                right: 5,
                                bottom: 5,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: const Color(0xb0000000),
                                    borderRadius: BorderRadius.circular(0),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      badge,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                        child: Text(
                          video.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w500,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (onDetails case final show?)
          Positioned(
            top: 5,
            left: 5,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: BorderRadius.circular(6),
              ),
              child: actionIcon(
                system.FluentIcons.info_20_regular,
                'Video details',
                show,
              ),
            ),
          ),
        if (onRemove case final remove?)
          Positioned(
            top: 5,
            right: 5,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppPalette.of(context).surface,
                borderRadius: BorderRadius.circular(6),
              ),
              child: actionIcon(
                system.FluentIcons.dismiss_16_regular,
                'Remove favorite',
                remove,
              ),
            ),
          ),
      ],
    );
  }
}
