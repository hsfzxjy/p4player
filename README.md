<div align="center">

<img src="docs/branding/p4player.png" alt="P4Player logo" width="96" height="96" />

<h1>P4Player</h1>

</div>

P4Player is a personal video player for Windows and Android. Its first playable build focuses on responsive playback controls inspired by Bilibili. It uses Flutter, `media_kit`, and `fluent_ui`.

## Optional server

Connect the Windows or Android app to a self-hosted P4Player library to search
server metadata and sync favorites across devices. See [server connection setup](docs/server-connection.md).

## Pages and tabs

The address bar opens websites, local video files, and internal pages. Paste an HTTP(S) address to browse, or use **Open file** for a local video. Local video addresses use `file://`. The start page, settings and favorites are available at `p4p://home`, `p4p://settings` and `p4p://favorites`. A direct media link opens the standalone player; a webpage opens the embedded browser.

- **Windows:** Switch tabs in the top strip. Scroll the strip or use **Show all tabs** when it is full. Ctrl+T opens a tab, Ctrl+W closes it, and Ctrl+L focuses the address bar. Ctrl+R or F5 reloads the web page. Ctrl+Page Up and Ctrl+Page Down cycle through tabs. The blank space before the window buttons still supports dragging, double-click to maximize or restore, and right-click for the system window menu.
- **Android:** Tap the refresh icon inside the address bar to reload the page without opening the keyboard. The bottom bar offers Back, Forward, Tabs, Settings and Home. Tap **Tabs** to switch, open or close tabs without leaving the current page.
- **Session restore:** On restart, P4Player reopens the previous tabs in order, selects the last active tab, and restores each tab's Back and Forward entries. Inactive tabs reload only when selected. The session is stored on this device; it does not sync with a server. Restored media tabs open paused, not at their previous playback position.
- **Playback and resources:** Switching away pauses background playback. Up to two recent background media or browser views are kept for up to 45 seconds; older views are disposed. Returning to a reclaimed local video restores its position paused. Reclaimed webpages reload their current URL with best-effort scroll and URL history restoration; live website state is not guaranteed to survive.
- **Favorites and settings:** The star saves a video on this device; it does not copy a local file. Day mode is the default. Toggle **Night mode** under **Settings → Appearance**; the selection is saved. Settings also groups Playback and device-specific input preferences. Turn off **Enable animations** for instant interface transitions and touch feedback.

### Built-in browser

Enter a webpage URL in the address bar. Start a video using the website controls. If P4Player identifies a single playable source, it prepares the stream and switches to its own controls in place after the site player confirms it has stopped. Otherwise the site player remains available, or use **Play here** to pick a detected source. Close the inline player to restore the website controls. Fullscreen playback hides the tab and address UI as well as the Windows title bar or Android bottom bar.

The browser has its own cookies, storage, cache, and history. It does not read or modify profiles belonging to Chrome, Edge, or another browser. Windows uses an isolated WebView2 user data folder under the application's local data directory; Android uses its application sandbox.

Video takeover handles exposed HTTP(S) media sources, including dynamically inserted video elements, inline player configuration, and detectable HLS or DASH requests. The browser process owns any blob URLs. P4Player does not export browser credentials or bypass DRM; a browser-only or session-bound video may therefore remain in the WebView.

See [Web video discovery and takeover](docs/web-video-takeover.md) for supported source patterns, the handoff sequence, and troubleshooting.

### Default controls

| Windows                                                           | Android                                                                                                                                       |
| ----------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| Space plays or pauses. Left and Right seek five seconds.          | Tap to show or hide controls. Double-tap the left or right half to seek.                                                                      |
| Double-click or F toggles fullscreen. Escape exits.               | Drag horizontally to preview a time, then release to seek.                                                                                    |
| Mouse wheel or Up/Down adjusts the player volume. M toggles mute. | Swipe vertically on the left for app brightness or on the right for volume. Hold for 2x playback, then release to restore the previous speed. |

Keyboard mappings, wheel behavior, seek distance, and touch controls can be changed in settings. The overlay hides during playback when idle and reappears on hover or tap.

## Build from source

Use Flutter with the Windows and Android toolchains enabled. Run `flutter doctor -v` for local prerequisites. Windows also needs Microsoft Edge WebView2 Runtime and the NuGet CLI available on PATH when building the WebView2 plugin.

```sh
flutter pub get
flutter analyze
flutter test
flutter run -d windows
flutter build windows --release
flutter build apk --debug
```

For repeated Dart changes, keep the app running in debug mode and hot reload
(`r` in the terminal, or VS Code's Flutter Hot Reload command). Use
`flutter run --no-pub -d windows` or `flutter run --no-pub -d <android-device-id>`
after `flutter pub get` if dependencies have not changed. Restart and rebuild
after changing native code, plugins, or manifests. For a local ARM64 phone
APK, `flutter build apk --debug --no-pub --target-platform android-arm64`
omits the other ABIs; keep the default multi-ABI build for broader testing.

Windows bundles [Noto Sans SC](https://github.com/google/fonts/tree/main/ofl/notosanssc) for app UI text under the SIL Open Font License 1.1. The Windows build downloads the pinned font on first use, verifies its SHA-256, and reuses the verified build cache on subsequent builds. The font and its license are included in the Windows bundle; running the app does not require a download. Embedded webpages and native system dialogs keep their own fonts.

For desktop distribution or manual copying, keep the Windows runner and its adjacent DLLs and `data/` directory together. The Android debug APK is for local testing.

Self-hosted favorites sync and encrypted video support are not part of this build. The proposed [Sync and on-demand federation specification](docs/sync-federation-spec.md) is available for review.

## License

Licensed under the GNU Affero General Public License, version 3 only (`AGPL-3.0-only`). See [LICENSE](LICENSE).

## VPS sync server

The [VPS server implementation](server/vps/README.md) includes Linux build instructions and reproducible local HTTPS federation tests. The sync protocol and application UI remain independently versioned.
