# Connect P4Player to a server

The Windows and Android apps share the same v1 client. You need a running
[P4Player VPS server](../server/vps/README.md) with a certificate trusted by the
device. Enter the canonical HTTPS origin shown in the server configuration,
without an API path. Do not disable certificate checks or use a public IP with
a certificate issued to a different name.

## Create and pair

1. On the VPS, issue a short-lived operator invitation:
   `p4player-vps invite --purpose new_tenant`, with the same data directory,
   canonical origin and key options used for `serve`.
2. In **Settings → Server connection**, fill in the HTTPS origin and invitation,
   then choose **Create library**. The first client creates the tenant identity
   and holds its owner key. No operator credentials go into the app.
3. On the owner device (Windows or Android), choose **Pair another device**.
   On Android, open **Server connection**, choose **Scan pairing QR code**,
   and confirm the server address shown after scanning. The app will only
   contact that address after you confirm. On either platform you can also
   copy the one-time code, paste it on the other device, and choose
   **Pair this device**. Copy and paste also works if camera access is denied
   or if a large federation history does not fit in a single QR code.
   The QR and manual code carry the same invitation and signed topology, not
   a private owner key. Keep both secret until used or expired.
4. To explicitly re-pair an existing installation with the same library,
   pause its connection and enter a fresh one-time code from the owner.
   Previous device-scoped changes are retained locally and are not replayed
   automatically with the new device identity. A missing trusted endpoint is
   not an automatic reconnect.

The saved profile's **Tenant ID** is visible under **Server connection**
while connected or paused. Use **Copy ID** to copy it. The symmetric pixel
avatar is generated on-device using a fixed SHA-256-based algorithm. It
looks the same on every device for the same ID; compare the full ID when
the distinction matters.

## Remove a server connection

In **Settings → Server connection**, choose **Remove server** and confirm.
This forgets the server and its credentials only on this device. It does not
contact the server, revoke the device there, or remove independently saved
local favorites. Server-only entries disappear from this view, and the old
device's cached changes are not replayed into a new connection. Owners should
export a recovery card before removal if they may need to recover the library.

After removal, use **Create library** with a new operator invitation, or
**Pair this device** with a current pairing code.

## Recover on a new device

In **Settings → Server connection** on an owner device, export a **recovery
card**, then keep the original PNG and its recovery password separately.
The PNG contains an encrypted copy of the owner's current seed and the
signed public records needed to verify the library. It does not contain
device keys, the genesis seed, invitations, access tokens, favorites or a
database backup. The app verifies the encrypted file before offering it
for saving.

On a device without a saved server connection, choose **Restore recovery card**, select the original PNG, and enter its password. Check the tenant ID
and server address before confirming. The app only then contacts a previously
trusted server and checks its signed topology. Once verified, the restored
owner key authorizes a new device pairing without copying any old device
identity. Existing devices are not removed or revoked.

Save or transfer the original as a **file**. A screenshot or a re-encoded
image may look identical but does not contain the encrypted recovery data.
Refresh the card after topology or owner key changes. If no server pinned
by the card is reachable, or its signed history cannot verify the current
topology, recovery stops rather than trusting a replacement address. The
card cannot restore lost server storage or a lost password.

## Search and sync

- **Favorites → Search server** looks up server matches without a preliminary
  download. Local matches remain available during that query. Uppercase
  `AND` and `OR` are positive operators; `AND` binds first. Single Han
  characters are valid search terms.
- **Settings → Server connection → Sync favorites** is explicit. Connecting
  or searching alone does not upload existing favorites. Sync sends eligible
  catalog metadata and reads back the server changes. Local videos and
  thumbnails are not uploaded. An ordinary MP4, HLS, or DASH address, or an
  extensionless address already verified by playback, can sync alongside the
  source page. The client rejects known credential markers, suspicious opaque
  tokens and local/private locators without stripping query parameters. This
  is a portability heuristic, not a lifetime guarantee or a check of the
  host's DNS answers and redirects.
- Opening a synced favorite tries a portable direct link on this device,
  without replaying browser request headers or credentials. It opens the
  source webpage if the direct link fails before playback or is absent.
  Reopening that video's webpage doesn't lose its saved status when there
  is enough evidence to recognize the same video again.
- Losing the writer does not turn a replica into a writer. If the device has
  an eligible unexpired signed search grant, it can read from a verified
  replica. Results are marked read-only and can lag. Writes stay queued until
  the certified writer is available.
- The device and owner private keys are stored in the platform secure store.
  Tokens are short-lived and kept in memory; the scoped metadata cache and
  durable outbox are separate app-local data. A lost installation is not an
  operator backup or automatic account recovery mechanism.

This client does not expose server operator administration, federation editing
or absorption jobs. If the current API requires a snapshot reset and cannot
issue a delta cursor from the snapshot boundary, the next manual sync may need
another snapshot. Queries do not require one. See the [integration tests](../integration_test/README.md)
for replayable Windows and Android verification against real HTTPS fixtures.

## Private favorites

Open the Favorites page and choose **Private favorites**. Use the operating
system's device verification to unlock the private view. Configure a device
screen lock or Windows Hello first if local verification is unavailable.
If Windows does not show a verification prompt, set up a Windows Hello PIN
under Windows Settings → Accounts → Sign-in options.
Use a favorite's action menu to move it between ordinary and private favorites.
The player has an ordinary star and a separate star with a lock for Private
favorites. Each shows the saved state of the video currently playing. A private
star does not add the title, thumbnail or URL to the locked ordinary list.
If a video is already private, the ordinary star does not make it public.
Unlock Private favorites to move it back or remove it.
Use **Lock** in Private favorites to close the private view and its open pages.
Switching away from or minimizing the app does not lock it. If you are
handing over the device, lock the private view first. The app always starts
locked.

The cloud button next to the address-bar menu shows whether a server is
connected, local changes are waiting, sync is running, or sync needs
attention. Click the upload or checkmark icon to sync. An unconnected,
paused, or failed state opens Settings in a new tab. Sync status does not
count local-only favorites that cannot be sent to a server.

An existing pairing and its favorites cache reopen on app launch, even
offline. If restore fails, Settings reports the failed stage (reading the
profile, verifying the saved identity, or loading the cache) without
printing credentials or favorite data. The stored profile is not cleared.

Private favorites sync to newly updated paired clients in the same library;
no second library or additional pairing is needed. Use **Sync favorites** to
send changes from one device and receive them on another. An offline device
may still show an ordinary copy from before a move until it syncs. Playback
initiated from the private view is not added to P4Player's ordinary browsing
history and is not restored on startup. Independently visited pages are not
removed from ordinary history.

This is protection against casual viewing in the app. It does not conceal
records from the server, other authorized devices, or someone with access
to local files. It does not replace private browsing in the underlying browser.
