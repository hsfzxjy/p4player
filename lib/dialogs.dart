import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';

import 'controls.dart';

class MediaUrlDialog extends StatefulWidget {
  const MediaUrlDialog({super.key});
  @override
  State<MediaUrlDialog> createState() => _MediaUrlDialogState();
}

class _MediaUrlDialogState extends State<MediaUrlDialog> {
  final input = TextEditingController();
  bool invalid = false;

  void submit() {
    final value = input.text.trim();
    if (isMediaUrl(value)) {
      Navigator.of(context).pop(value);
    } else {
      setState(() => invalid = true);
    }
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ContentDialog(
    title: const Text('Open URL'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextBox(
          controller: input,
          autofocus: true,
          placeholder: 'https://example.com/video.mp4',
          onSubmitted: (_) => submit(),
        ),
        const SizedBox(height: 8),
        Text(
          invalid
              ? 'Enter a valid HTTP(S) media URL.'
              : 'Use a direct media URL, not a video page.',
          style: const TextStyle(color: Color(0xffa4afbc)),
        ),
      ],
    ),
    actions: [
      Button(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: submit, child: const Text('Open')),
    ],
  );
}

class ControlDialog extends StatefulWidget {
  const ControlDialog({
    super.key,
    required this.settings,
    required this.onChange,
  });
  final ControlSettings settings;
  final VoidCallback onChange;

  @override
  State<ControlDialog> createState() => _ControlDialogState();
}

class _ControlDialogState extends State<ControlDialog> {
  PlayerAction? capturing;
  String? keyError;
  final captureFocus = FocusNode();
  ControlSettings get settings => widget.settings;

  void change(VoidCallback action) {
    setState(action);
    widget.onChange();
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
      setState(() => capturing = null);
      return KeyEventResult.handled;
    }
    if (key.keyLabel.isEmpty ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isShiftPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return KeyEventResult.handled;
    }
    if (!settings.bind(action, key)) {
      setState(() => keyError = 'That key is already assigned.');
    } else {
      change(() {
        capturing = null;
        keyError = null;
      });
    }
    return KeyEventResult.handled;
  }

  Widget option<T>(
    String label,
    T value,
    List<T> values,
    String Function(T) name,
    ValueChanged<T> update,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 9),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        ComboBox<T>(
          value: value,
          items: [
            for (final item in values)
              ComboBoxItem<T>(value: item, child: Text(name(item))),
          ],
          onChanged: (item) {
            if (item != null) change(() => update(item));
          },
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => ContentDialog(
    title: const Text('Playback controls'),
    content: Focus(
      focusNode: captureFocus,
      onKeyEvent: capture,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            option<int>(
              'Seek step',
              settings.seekSeconds,
              [3, 5, 10, 15, 30],
              (item) => '$item s',
              (item) => settings.seekSeconds = item,
            ),
            if (Platform.isWindows) ...[
              option<WheelAction>(
                'Mouse wheel',
                settings.wheel,
                WheelAction.values,
                (item) => item.label,
                (item) => settings.wheel = item,
              ),
              ToggleSwitch(
                checked: settings.mouseDoubleTap,
                onChanged: (value) =>
                    change(() => settings.mouseDoubleTap = value),
                content: const Text('Double-click fullscreen'),
              ),
              const SizedBox(height: 16),
              const Text(
                'Keyboard shortcuts',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              for (final action in PlayerAction.values)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Expanded(child: Text(action.label)),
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
                              : (settings.keys[action] ==
                                        LogicalKeyboardKey.space
                                    ? 'Space'
                                    : settings.keys[action]!.keyLabel),
                        ),
                      ),
                    ],
                  ),
                ),
              if (keyError != null)
                Text(
                  keyError!,
                  style: const TextStyle(color: Color(0xffffaaa7)),
                ),
            ] else ...[
              option<double>(
                'Hold speed',
                settings.holdSpeed,
                [1, 1.5, 2, 2.5, 3],
                (item) => item == 1 ? 'Disabled' : '${item}x',
                (item) => settings.holdSpeed = item,
              ),
              option<SlideAction>(
                'Left vertical swipe',
                settings.leftSlide,
                SlideAction.values,
                (item) => item.label,
                (item) => settings.leftSlide = item,
              ),
              option<SlideAction>(
                'Right vertical swipe',
                settings.rightSlide,
                SlideAction.values,
                (item) => item.label,
                (item) => settings.rightSlide = item,
              ),
              ToggleSwitch(
                checked: settings.touchDoubleTap,
                onChanged: (value) =>
                    change(() => settings.touchDoubleTap = value),
                content: const Text('Double-tap sides to seek'),
              ),
              const SizedBox(height: 10),
              ToggleSwitch(
                checked: settings.touchScrub,
                onChanged: (value) => change(() => settings.touchScrub = value),
                content: const Text('Swipe horizontally to seek'),
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      FilledButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Done'),
      ),
    ],
  );
}
