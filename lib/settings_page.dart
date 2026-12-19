import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_settings.dart';
import 'controls.dart';
import 'app_theme.dart';
import 'app_typography.dart';
import 'server_connection/connection_settings.dart';
import 'server_connection/server_connection.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.settings, this.connection});
  final AppSettings settings;
  final ServerConnection? connection;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final captureFocus = FocusNode();
  PlayerAction? capturing;
  String? keyError;

  ControlSettings get controls => widget.settings.controls;

  void change(VoidCallback action) {
    setState(action);
    widget.settings.saveControls();
  }

  @override
  void dispose() {
    captureFocus.dispose();
    super.dispose();
  }

  KeyEventResult capture(FocusNode node, KeyEvent event) {
    final action = capturing;
    if (action == null || event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      setState(() {
        capturing = null;
        keyError = null;
      });
      return KeyEventResult.handled;
    }
    final keyboard = HardwareKeyboard.instance;
    if (key.keyLabel.isEmpty ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isShiftPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.handled;
    }
    if (!controls.bind(action, key)) {
      setState(() => keyError = 'That key is already assigned.');
    } else {
      change(() {
        capturing = null;
        keyError = null;
      });
    }
    return KeyEventResult.handled;
  }

  Widget section(String title, List<Widget> rows, {IconData? icon}) => Padding(
    padding: EdgeInsets.only(bottom: AppType.windows ? 16 : 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              if (AppType.windows && icon != null) ...[
                Icon(icon, size: 18, color: AppPalette.of(context).accent),
                const SizedBox(width: 8),
              ],
              Flexible(child: Text(title, style: AppType.section)),
            ],
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: AppPalette.of(context).surface,
            border: Border.all(color: AppPalette.of(context).separator),
            borderRadius: BorderRadius.circular(AppType.windows ? 5 : 8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              children: [
                for (var i = 0; i < rows.length; i++) ...[
                  if (i > 0) const Divider(size: 1),
                  Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: AppType.windows ? 8 : 11,
                    ),
                    child: rows[i],
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget row(String title, Widget control, {String? description}) => Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title),
            if (description != null) ...[
              const SizedBox(height: 3),
              Text(
                description,
                style: AppType.caption.copyWith(
                  color: AppPalette.of(context).muted,
                ),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(width: 12),
      control,
    ],
  );

  Widget option<T>(
    String title,
    T current,
    List<T> values,
    String Function(T) name,
    ValueChanged<T> update, {
    bool enabled = true,
  }) => row(
    title,
    Button(
      onPressed: enabled
          ? () async {
              final selected = await showDialog<T>(
                context: context,
                builder: (context) => ContentDialog(
                  title: Text(title),
                  content: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final value in values)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Button(
                              onPressed: () => Navigator.of(context).pop(value),
                              child: Text(name(value)),
                            ),
                          ),
                      ],
                    ),
                  ),
                  actions: [
                    Button(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
              );
              if (mounted && selected != null) change(() => update(selected));
            }
          : null,
      child: Text(name(current)),
    ),
  );

  Widget toggle(
    String label,
    bool value,
    ValueChanged<bool> update, {
    bool enabled = true,
    String? description,
  }) => row(
    label,
    Semantics(
      label: label,
      child: ToggleSwitch(
        checked: value,
        onChanged: enabled ? (next) => change(() => update(next)) : null,
      ),
    ),
    description: description,
  );

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: AppPalette.of(context).background,
    child: SafeArea(
      child: Focus(
        focusNode: captureFocus,
        onKeyEvent: capture,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!AppType.windows) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 14, 8),
                child: Text('Settings', style: AppType.page),
              ),
              const Divider(size: 1),
            ],
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: AppType.windows ? 720 : 640,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (AppType.windows) ...[
                          Text('Settings', style: AppType.page),
                          const SizedBox(height: 16),
                        ],
                        if (widget.connection case final server?)
                          section('Server connection', [
                            ConnectionSettings(connection: server),
                          ], icon: system.FluentIcons.cloud_20_regular),
                        section('Appearance', [
                          row(
                            'Night mode',
                            ListenableBuilder(
                              listenable: widget.settings,
                              builder: (_, _) => Semantics(
                                label: 'Night mode',
                                child: ToggleSwitch(
                                  key: const ValueKey('night-mode'),
                                  checked: widget.settings.nightMode,
                                  onChanged: widget.settings.setNightMode,
                                ),
                              ),
                            ),
                            description: AppType.windows ? null : 'Switch from the default day colors to a dark interface.',
                          ),
                          row(
                            'Enable animations',
                            Semantics(
                              label: 'Enable animations',
                              child: ToggleSwitch(
                                key: const ValueKey('enable-animations'),
                                checked: widget.settings.animationsEnabled,
                                onChanged: (value) => setState(
                                  () => widget.settings.setAnimations(value),
                                ),
                              ),
                            ),
                            description: AppType.windows
                                ? null
                                : 'Animate interface transitions.',
                          ),
                        ], icon: system.FluentIcons.color_20_regular),
                        section('Playback', [
                          option<int>(
                            'Seek step',
                            controls.seekSeconds,
                            [3, 5, 10, 15, 30],
                            (value) => '$value s',
                            (value) => controls.seekSeconds = value,
                          ),
                        ], icon: system.FluentIcons.play_circle_20_regular),
                        if (defaultTargetPlatform ==
                            TargetPlatform.windows) ...[
                          section('Mouse', [
                            option<WheelAction>(
                              'Mouse wheel',
                              controls.wheel,
                              WheelAction.values,
                              (value) => value.label,
                              (value) => controls.wheel = value,
                            ),
                            toggle(
                              'Double-click fullscreen',
                              controls.mouseDoubleTap,
                              (value) => controls.mouseDoubleTap = value,
                            ),
                          ], icon: system.FluentIcons.cursor_20_regular),
                          section('Keyboard shortcuts', [
                            for (final action in PlayerAction.values)
                              row(
                                action.label,
                                Button(
                                  onPressed: () {
                                    setState(() {
                                      capturing = action;
                                      keyError = null;
                                    });
                                    captureFocus.requestFocus();
                                  },
                                  child: Text(
                                    capturing == action
                                        ? 'Press a key'
                                        : controls.keys[action] ==
                                              LogicalKeyboardKey.space
                                        ? 'Space'
                                        : controls.keys[action]!.keyLabel,
                                  ),
                                ),
                              ),
                            if (keyError != null)
                              Text(
                                keyError!,
                                style: TextStyle(
                                  color: AppPalette.of(context).error,
                                ),
                              ),
                          ], icon: system.FluentIcons.keyboard_20_regular),
                        ] else
                          section('Touch gestures', [
                            option<double>(
                              'Hold speed',
                              controls.holdSpeed,
                              [1, 1.5, 2, 2.5, 3],
                              (value) => value == 1 ? 'Disabled' : '$value x',
                              (value) => controls.holdSpeed = value,
                            ),
                            option<SlideAction>(
                              'Left vertical swipe',
                              controls.leftSlide,
                              SlideAction.values,
                              (value) => value.label,
                              (value) => controls.leftSlide = value,
                            ),
                            option<SlideAction>(
                              'Right vertical swipe',
                              controls.rightSlide,
                              SlideAction.values,
                              (value) => value.label,
                              (value) => controls.rightSlide = value,
                            ),
                            toggle(
                              'Double-tap gestures',
                              controls.touchDoubleTap,
                              (value) => controls.touchDoubleTap = value,
                            ),
                            for (final zone in TapZone.values)
                              option<DoubleTapAction>(
                                '${zone.label} double-tap',
                                controls.touchDoubleTapActions[zone]!,
                                DoubleTapAction.values,
                                (value) => value.label,
                                (value) =>
                                    controls.touchDoubleTapActions[zone] =
                                        value,
                                enabled: controls.touchDoubleTap,
                              ),
                            toggle(
                              'Swipe horizontally to seek',
                              controls.touchScrub,
                              (value) => controls.touchScrub = value,
                            ),
                            toggle(
                              'Nonlinear swipe seeking',
                              controls.nonlinearTouchScrub,
                              (value) => controls.nonlinearTouchScrub = value,
                              enabled: controls.touchScrub,
                              description: 'Swipe slowly to fine-tune or faster to seek farther.',
                            ),
                          ]),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
