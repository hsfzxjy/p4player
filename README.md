# p4player

p4player is a personal video player for Windows and Android. Its first playable build focuses on responsive playback controls inspired by Bilibili. It uses Flutter, `media_kit`, and `fluent_ui`.

## Play a video

- **Open file** uses the native file picker. **Open URL** accepts a direct HTTP(S) media URL, such as an MP4 or supported HLS playlist, not the address of a video web page.
- The star saves a favorite on the current device. Local favorites refer to a file rather than copying it.
- **Control settings** saves player-specific input preferences across restarts.

### Default controls

| Windows | Android |
| --- | --- |
| Space plays or pauses. Left and Right seek five seconds. | Tap to show or hide controls. Double-tap the left or right half to seek. |
| Double-click or F toggles fullscreen. Escape exits. | Drag horizontally to preview a time, then release to seek. |
| Mouse wheel or Up/Down adjusts the player volume. M toggles mute. | Swipe vertically on the left for app brightness or on the right for volume. Hold for 2x playback, then release to restore the previous speed. |

Keyboard mappings, wheel behavior, seek distance, and touch controls can be changed in settings. The overlay hides during playback when idle and reappears on hover or tap.

## Build from source

Use Flutter with the Windows and Android toolchains enabled. Run `flutter doctor -v` for local prerequisites.

```sh
flutter pub get
flutter analyze
flutter test
flutter run -d windows
flutter build windows --release
flutter build apk --debug
```

For desktop distribution or manual copying, keep the Windows runner and its adjacent DLLs and `data/` directory together. The Android debug APK is for local testing.

Website-specific link extraction, self-hosted favorites sync, and encrypted video support are not part of this build.

## License

Licensed under the GNU Affero General Public License, version 3 only (`AGPL-3.0-only`). See [LICENSE](LICENSE).
