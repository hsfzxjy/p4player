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
