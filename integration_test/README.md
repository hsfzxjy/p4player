# Native VPS integration test

The same Flutter test runs on Windows and a dedicated Android emulator. It drives the real app against a disposable VPS running the same binary as production, over authenticated TLS. It verifies both first-device enrollment and existing-library pairing, remote Boolean search with single Han characters before any full sync, and a manual sync that uploads a local favorite and restores remote favorites from its cached snapshot. The paired-platform run also verifies that Android can search for the favorite uploaded by Windows.

1. Build the VPS with SQLCipher and FTS5 using the [VPS instructions](../server/vps/README.md). On Windows, run the VPS in WSL with localhost forwarding enabled. In its terminal run the following from the repository root (use an unused, local-only output directory):

   ```sh
   python3 -B server/vps/conformance/native_fixture.py \
     --binary /tmp/p4player-vps \
     --defines-dir _private/vps-native-run
   ```

   The fixture prints its loopback port. Each platform's JSON file contains a separate one-use invitation and ephemeral CA. Do **not** commit, publish, or reuse these files. Launch tests within 14 minutes. If an invitation has been used or expired, stop the fixture and start a new one with a fresh output directory. The fixture cleans up issued files and its local test VPS when stopped.

2. From the repository root on Windows, with Flutter on PATH:

   ```powershell
   flutter test integration_test/server_connection_test.dart -d windows --dart-define-from-file=_private/vps-native-run/windows.json
   ```

3. Start a disposable Android emulator. Replace the ADB serial and port in this example with those of the **emulator** and fixture. Do not target a phone.

   ```powershell
   adb -s emulator-5580 reverse tcp:53750 tcp:53750
   flutter test integration_test/server_connection_test.dart -d emulator-5580 --dart-define-from-file=_private/vps-native-run/android.json --dart-define=P4PLAYER_VPS_EXPECT_PEER_UPLOAD=true
   adb -s emulator-5580 reverse --remove tcp:53750
   ```

Run the Windows test first against the same fixture for the cross-platform assertion. To run Android alone, omit the final Dart define.

The ADB reverse keeps the same signed HTTPS origin on both platforms. The fixture CA is trusted only by the injected test HTTP client; normal certificate and hostname verification remain enabled. No certificate is installed into Windows, Android, or the production app. All seeded records are synthetic, and the test storage is disposable.

## Encrypted recovery card against a VPS

Use a fresh disposable native VPS fixture as above. Each platform consumes
its own operator invitation. Run on Windows:

```powershell
flutter test integration_test/recovery_card_test.dart -d windows --dart-define-from-file=_private/vps-native-run/windows.json
```

For Android, set up the emulator ADB reverse for that same fixture port,
then run:

```powershell
flutter test integration_test/recovery_card_test.dart -d emulator-5580 --dart-define-from-file=_private/vps-native-run/android.json
```

The test exports a real encrypted PNG, verifies that unlocking (including
a wrong passphrase) makes no network request, and restores a fresh device
into the same library. Both devices must still be able to query the
original data, and the recovered owner must be able to mint a new pairing
invite. No real card, password, or deployment is required.

## Android camera pairing

For the real camera path, start a fresh disposable fixture as above, then
render its Android invitation with the same QR widget shipped in the app:

```powershell
flutter test test/pairing_qr_test.dart --dart-define=P4PLAYER_QR_CAMERA_FIXTURE=_private/vps-native-run/android.json --dart-define=P4PLAYER_QR_CAMERA_IMAGE=_private/vps-native-run/camera.png
```

Start the Android emulator with `-camera-back imagefile:<absolute-path-to-camera.png>`
(requires an emulator version supporting image-backed cameras). On that
emulator only, install the debug APK and grant the camera permission before
the test. Set up the same ADB reverse as above, using the fixture's port.

```powershell
adb -s emulator-5580 shell pm grant io.github.hsfzxjy.p4player android.permission.CAMERA
flutter test integration_test/server_connection_test.dart -d emulator-5580 --dart-define-from-file=_private/vps-native-run/android.json --dart-define=P4PLAYER_VPS_SCAN_PAIRING_QR=true
```

The test waits for the scanned server confirmation, pairs only after the
explicit tap, then confirms the library identity and searches it. Both clients
verify that the owner sees a QR code. Keep camera images out of Git: like the
Dart defines, they contain one-time fixture credentials.

If an emulator crops the image-backed camera frame, add
`--dart-define=P4PLAYER_VPS_SCAN_STILL_IMAGE=true` to the preceding test
command instead. The test renders the same QR widget inside the app and
verifies native Android QR decoding and the confirmation/enrollment flow,
not live camera input.

## Synced favorite playback

```powershell
flutter test integration_test/favorite_direct_fallback_test.dart -d windows
flutter test integration_test/favorite_direct_fallback_test.dart -d emulator-5580
flutter test integration_test/favorite_playback_marker_test.dart -d windows --dart-define=P4PLAYER_NATIVE_FAVORITE_MARKER_TEST=true
```

The fallback test uses a local HTTP 410 response and checks that no Cookie,
Authorization, or Referer is replayed on the direct attempt. The marker test
requires `ffmpeg.exe` on PATH; it generates a clip and stages a page-only
favorite in a disposable sync cache, then passes a newly resolved media URL
through the native handoff and checks the saved marker. Neither test contacts
a deployed server or uses a private site.

For the marker test on Android, pass a short synthetic H.264 clip as
`P4PLAYER_NATIVE_FAVORITE_FIXTURE_B64` in a private Dart defines file,
along with `P4PLAYER_NATIVE_FAVORITE_MARKER_TEST=true`. On a software
rendering emulator, also set `P4PLAYER_EMULATOR_VIDEO=true`. Keep the clip
small enough for the Windows Gradle command line; use a solid-color,
six-second clip at 2 fps with encoder SEI removed. Do not commit the fixture
bytes or the defines file.

## Test an existing deployment

Use only a deployment explicitly authorized for synthetic test writes. An operator must provide three fresh **test-only** invitations in a local private JSON file with keys `seed`, `windows`, and `android`. The helper uses the first invitation to create a new synthetic library and seeds it over verified HTTPS. The two clients each use a separate invite for the enrollment check and a one-time pairing code for the shared test library. Existing tenant data is not used.

```powershell
python -B server/vps/conformance/native_remote_fixture.py --origin https://127.0.0.1:18443 --ca _private/vps-ca.pem --invitations _private/vps-invitations.json --defines-dir _private/vps-deployed-test
flutter test integration_test/server_connection_test.dart -d windows --dart-define-from-file=_private/vps-deployed-test/windows.json
adb -s emulator-5580 reverse tcp:18443 tcp:18443
flutter test integration_test/server_connection_test.dart -d emulator-5580 --dart-define-from-file=_private/vps-deployed-test/android.json --dart-define=P4PLAYER_VPS_EXPECT_PEER_UPLOAD=true
adb -s emulator-5580 reverse --remove tcp:18443
```

The example assumes an operator-provided SSH forward on that exact host-side loopback port; keep the same HTTPS origin as the VPS advertises. For a publicly reachable deployment with a trusted certificate, omit `--ca` to use the OS trust roots and omit the ADB reverse. The helper neither opens a tunnel nor stops the VPS. Clean up the generated defines and operator-invitation files after testing, allow the one-use credentials to expire, and handle any deployed synthetic tenant removal separately as an operator action.

## Android double-tap gestures

Use a disposable emulator with a debug build installed and an ordinary local
seekable video of at least 30 seconds. For example, generate a synthetic MP4
with FFmpeg. Copy it into the debug app's files directory, then pass the path
with P4PLAYER_TAP_FIXTURE. With animations both enabled and disabled, the
test exercises actual playback and seeking and checks that single taps near
the top, middle, and bottom reveal hidden controls. When the bar is visible,
its play button must still receive the tap. Double taps must leave the
bar unchanged on both tap frames and after the player changes state.

```powershell
ffmpeg -f lavfi -i testsrc2=size=160x90:rate=15 -t 35 -c:v libx264 -pix_fmt yuv420p _private/double-tap-fixture.mp4
@'
from pathlib import Path
import subprocess

adb = ["adb", "-s", "emulator-5580"]
assert "OK" in subprocess.check_output(adb + ["emu", "avd", "name"], text=True).split()
command = "run-as io.github.hsfzxjy.p4player sh -c 'mkdir -p files && cat > files/p4p-double-tap-fixture.mp4'"
subprocess.run(adb + ["exec-in", command],
               input=Path("_private/double-tap-fixture.mp4").read_bytes(), check=True)
'@ | python -
flutter test integration_test/android_double_tap_test.dart -d emulator-5580 --dart-define=P4PLAYER_EMULATOR_VIDEO=true --dart-define=P4PLAYER_TAP_FIXTURE=/data/user/0/io.github.hsfzxjy.p4player/files/p4p-double-tap-fixture.mp4
```
\
## Private favorites across paired devices

Use a fresh disposable HTTPS fixture from the first section for each target,
then select its matching defines file. Both targets run the same acceptance
test against two isolated device profiles in the same library:

    flutter test integration_test/private_favorites_test.dart -d windows --dart-define-from-file=_private/vps-native-run/windows.json
    flutter test integration_test/private_favorites_test.dart -d emulator-5580 --dart-define-from-file=_private/vps-native-run/android.json

Set up the Android fixture port with ADB reverse as above; do not use a
physical device or production server. The test verifies an ordinary favorite
appears on the paired device, moving it to private removes it from ordinary
search and lookup while preserving the original ID, a stale ordinary upsert
cannot unhide it, and an explicit move back is visible on the first device.
This covers synchronization and scope enforcement, not the OS unlock prompt.
