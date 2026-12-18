import 'package:fluent_ui/fluent_ui.dart';

import 'app_theme.dart';
import 'video_details.dart';

class BrowserPlaybackCheckpoint {
  const BrowserPlaybackCheckpoint({
    required this.position,
    required this.title,
    required this.details,
    required this.volume,
    required this.rate,
  });

  final Duration position;
  final String title;
  final VideoDetails details;
  final double volume, rate;
}

class BrowserPlaybackRecoveryNotice extends StatelessWidget {
  const BrowserPlaybackRecoveryNotice({
    super.key,
    required this.reconnecting,
    required this.attempt,
    required this.maxAttempts,
    required this.onRetry,
    this.onRefresh,
    this.onExitFullscreen,
    this.locked = false,
  });

  final bool reconnecting, locked;
  final int attempt, maxAttempts;
  final VoidCallback onRetry;
  final VoidCallback? onRefresh, onExitFullscreen;

  @override
  Widget build(BuildContext context) => FluentTheme(
    data: AppPalette.night.theme,
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xe6111418),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    reconnecting
                        ? 'Reconnecting ($attempt/$maxAttempts)…'
                        : 'Playback interrupted.',
                    style: const TextStyle(color: Colors.white),
                    textAlign: TextAlign.center,
                  ),
                ),
                if (!locked && (!reconnecting || onExitFullscreen != null)) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    alignment: WrapAlignment.center,
                    children: [
                      if (!reconnecting)
                        Button(onPressed: onRetry, child: const Text('Retry')),
                      if (!reconnecting && onRefresh != null)
                        Button(
                          onPressed: onRefresh,
                          child: const Text('Refresh page'),
                        ),
                      if (onExitFullscreen != null)
                        Button(
                          onPressed: onExitFullscreen,
                          child: const Text('Exit fullscreen'),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
