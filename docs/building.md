# Build P4Player from source

The Windows and Android app uses Flutter, `media_kit`, and `fluent_ui`. Set up the Flutter SDK and the toolchain for your target, then run `flutter doctor -v` to check prerequisites. Windows also needs the Microsoft Edge WebView2 Runtime and the NuGet CLI on PATH to build the WebView2 plugin.

From the repository root:

```sh
flutter pub get
flutter analyze
flutter test
```

## Windows

```sh
flutter run -d windows
flutter build windows --release
```

When copying or distributing a Windows build, keep the runner executable, adjacent DLLs, and `data/` directory together. The build downloads and verifies a pinned copy of [Noto Sans SC](https://github.com/google/fonts/tree/main/ofl/notosanssc) and reuses the verified cache. The font and its SIL Open Font License 1.1 ship with the Windows bundle, so running the app does not download the font. Embedded webpages and native system dialogs keep their own fonts.

## Android

```sh
flutter devices
flutter run -d <android-device-id>
flutter build apk --debug
```

A debug APK is intended for local testing. To test on an ARM64 phone after fetching dependencies, `flutter build apk --debug --no-pub --target-platform android-arm64` omits other architectures. Keep the default multi-ABI build for broader testing.

## Development loop

For Dart-only changes, keep the debug app running and hot reload with `r` in the terminal or **Flutter Hot Reload** in VS Code. After `flutter pub get`, pass `--no-pub` to `flutter run` if dependencies haven't changed. Restart and rebuild after editing native code, plugins, or manifests.

The [VPS server build and tests](../server/vps/README.md) are separate from the app build.
