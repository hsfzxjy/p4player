import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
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
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 7),
                      child: Image(
                        image: AssetImage('assets/branding/titlebar.png'),
                        width: 16,
                        height: 16,
                        semanticLabel: 'P4Player',
                      ),
                    ),
                    Expanded(child: widget.header),
                    Semantics(
                      label: 'Minimize',
                      child: WindowCaptionButton.minimize(
                        icon: const Icon(
                          system.FluentIcons.subtract_16_regular,
                        ),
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
                                icon: const Icon(
                                  system.FluentIcons.square_multiple_16_regular,
                                ),
                                brightness: brightness,
                                onPressed: window.unmaximize,
                              )
                            : WindowCaptionButton.maximize(
                                icon: const Icon(
                                  system.FluentIcons.square_16_regular,
                                ),
                                brightness: brightness,
                                onPressed: window.maximize,
                              ),
                      ),
                    ),
                    Semantics(
                      label: 'Close window',
                      child: WindowCaptionButton.close(
                        icon: const Icon(system.FluentIcons.dismiss_16_regular),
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
