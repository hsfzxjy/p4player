import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:material_ui/material_ui.dart' as m;
import 'package:window_manager/window_manager.dart';

import 'app_theme.dart';
import 'workspace_tab_chrome.dart';

Window? prepareWindowsChrome() {
  if (!Platform.isWindows) return null;
  final window = WindowManager.instance.getCurrent();
  if (window == null) return null;
  window.titleBarStyle = TitleBarStyle.hidden;
  return window.titleBarStyle == TitleBarStyle.hidden ? window : null;
}

class WindowsWindowChrome extends StatefulWidget {
  const WindowsWindowChrome({
    super.key,
    required this.window,
    required this.child,
    required this.header,
  });
  final Window window;
  final Widget child, header;

  @override
  State<WindowsWindowChrome> createState() => _WindowsWindowChromeState();
}

class _WindowsWindowChromeState extends State<WindowsWindowChrome> {
  late final ListenerId listener;

  @override
  void initState() {
    super.initState();
    listener = widget.window.addListener((event) {
      if (event is WindowMaximizedEvent ||
          event is WindowRestoredEvent ||
          event is WindowEnteredFullScreenEvent ||
          event is WindowExitedFullScreenEvent) {
        if (mounted) setState(() {});
      }
    });
  }

  @override
  void dispose() {
    widget.window.removeListener(listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final window = widget.window;
    final maximized = window.isMaximized;
    final full = window.isFullScreen;
    final palette = AppPalette.of(context);
    final brightness = palette.brightness;
    return VirtualWindowFrame(
      window: window,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!full)
            ColoredBox(
              color: palette.chrome,
              child: SizedBox(
                height: compactDesktopChromeHeight(context),
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      child: Icon(
                        m.Icons.play_circle_outline,
                        color: palette.accent,
                        size: 17,
                      ),
                    ),
                    Expanded(child: widget.header),
                    Semantics(
                      label: 'Minimize',
                      child: WindowCaptionButton.minimize(
                        brightness: brightness,
                        onPressed: window.minimize,
                      ),
                    ),
                    MaximizeButtonArea(
                      window: window,
                      child: Semantics(
                        label: maximized ? 'Restore window' : 'Maximize',
                        child: maximized
                            ? WindowCaptionButton.unmaximize(
                                brightness: brightness,
                                onPressed: window.unmaximize,
                              )
                            : WindowCaptionButton.maximize(
                                brightness: brightness,
                                onPressed: window.maximize,
                              ),
                      ),
                    ),
                    Semantics(
                      label: 'Close window',
                      child: WindowCaptionButton.close(
                        brightness: brightness,
                        onPressed: window.close,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(child: widget.child),
        ],
      ),
    );
  }
}
