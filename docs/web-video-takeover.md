# Web video discovery and takeover

This is the implementation reference for the embedded browser on Windows and
Android. **Detected, playable, and taken over are different states.** A URL in
Play Here is a candidate, not proof that the native decoder can play it or that
the browser player can be safely stopped.

## Entry points

- An address with a recognized media file extension opens the standalone player.
  An ordinary HTTP(S) page opens the embedded WebView. An extensionless stream
  cannot be inferred from the address alone, but may be discovered inside a page.
- In a webpage, a recent pointer interaction followed by an eligible video
  playing can trigger an automatic offer. Autoplay by itself does not authorize
  takeover. Before handoff, the site's poster, episode picker, and controls
  are left alone.
- Use the **P4P** button next to a video to target that element explicitly, or
  **Play Here** to open the detected candidate directly or choose among several.
  A candidate with no usable on-page anchor cannot be mounted in place.
- The static HTML resolver in [`web_video_resolver.dart`](../lib/web_video_resolver.dart)
  has its own tests but is not the live WebView pipeline. It is not a fallback
  that navigates the user away from the current page.

## Discovery by source pattern

| Pattern | How P4Player discovers it | How takeover proceeds |
| --- | --- | --- |
| Direct HTML video | Read `currentSrc`, the element's `src`, and child `<source>` elements. Associate them with the actual video rectangle. | Try the active source first and then eligible alternatives. The native player opens the URL directly and seeks where supported. |
| Video inserted by JavaScript or put inside an open Shadow DOM | Observe relevant DOM changes and media events. Discover existing and newly attached open roots, including non-composed media events inside them. Ignore empty placeholders when they would compete with a sourced video in the same shadow root. | Treat the actual media element as the anchor. Closed roots are not entered. |
| Embedded iframe | The script in the frame reports candidates to its parent. The parent associates them with the sending iframe and checks the reported document origin. Manual activation carries a path to the targeted video through nested frames. | Use the relevant surface in the embedding page; require participating frames to confirm that their media was stopped. A frame that cannot cooperate may still play normally in the WebView. |
| Inline player configuration | Inspect bounded inline script text for recognizable media URLs and `sources` arrays. Normalize common escaped forms, skip apparent next/previous links, and group likely renditions. Do not execute configuration text to extract a URL. | Use explicit defaults or related alternatives when the group is tied to the target. Avoid automatically taking an unmatched source if it may be a preroll; the element-level button can target an unambiguous configured group. |
| Blob-backed video with observed HLS or DASH | Classify page Fetch/XHR responses by URL or browser-visible MIME, including extensionless playlists and `audio/mpegurl`. A unique eligible blob-backed video is required. Probe recognized manifests before generic XML, using normal CORS without credentials, a 3.5-second deadline, and a 256 KiB read limit. Verify HLS structure or a well-formed `MPD`; reject explicit HLS key declarations, DASH `ContentProtection`, unrelated XML, and stale results. A verified HLS master suppresses its observed rendition and alternate-audio URLs. | Stream the verified playlist instead of exposing its individual segment URLs. A validated MPD uses ordinary DASH playback unless the faster paths below apply. If no independent source can be verified, leave the site alone. |
| Verified HLS master with self-contained variants | Read a supported media playlist from a moderate, same-origin HTTPS rendition when its CODECS declare both video and audio and no external tracks are referenced. Otherwise keep the original master. | Retain the master as the on-page identity. A verified self-contained rendition avoids the native demuxer probing every bitrate before showing a frame. External audio, subtitle, and caption groups are not stripped. |
| Blob-backed video fed by a standalone fragmented MP4 | Observe a successful `video/mp4` Fetch/XHR response, then request at most the first 64 KiB with `Range` and no credentials. Require the server's `206` and readable `Content-Range`, file type and movie metadata before nonempty media data, and no recognized protected sample entries. Reject initialization-only responses and isolated media fragments. A candidate expires if its original blob is replaced. | Open the independently readable file through the normal native streaming path. For fragmented MP4, prefer its optional footer index or read fragments progressively rather than scanning the entire file first. This does not reassemble arbitrary MSE buffers, export browser blobs, or fall back to downloading a full file when the server does not support ranges. |
| Static, single-period DASH with separate MP4 or WebM tracks | In a verified manifest, recognize single-file `SegmentBase` representations with byte indexes and supported container/codec pairs. For example, AVC/AAC in MP4 and VP9 or AV1 with Opus in WebM can qualify. Prefer AVC and AAC when available without choosing a higher video resolution just for compatibility. The narrow pairing path requires independently addressable, same-origin HTTPS video and audio URLs relative to the manifest, with no credentials in the URLs. Prefer a video rendition up to 720p when available. | Open the pair as parallel tracks in mpv using a length-delimited EDL. Keep the manifest URL as the candidate identity. This file-pair path does not rewrite a DASH manifest. |
| Static, single-period DASH with fixed-duration numbered segments | Validate a narrow MP4 `SegmentTemplate` profile. Pick a moderate video and, when present, one audio representation. Preserve segment duration, timescale, start number, and total duration; only same-origin HTTPS init and media paths qualify. Do not project incompatible periods, multiple adaptation sets of the same type, timelines, signed segment URLs, or external media origins. | Write a short temporary MPD containing only the selected A/V tracks, not media bytes. The demuxer no longer opens every rendition before playback; the original address remains the source identity, and segment seeking stays available. Other manifests use the regular DASH path. |
| DRM, browser-only media, or a session-bound stream | Treat browser encrypted-media signals (`encrypted` or `mediaKeys`), scoped DRM configuration, and protected DASH manifests as protection signals. A network or decode failure alone is not evidence of DRM. Not all protected sources can be detected beforehand. | Do not take over detected protected media. Show a non-interactive **DRM** badge where a protected player is identified. Do not forward browser cookies or credentials, export browser-only blobs, disable certificate checks, or attempt to bypass the protection. The original player remains the supported path in these cases. |

Discovery is scoped to the current route, including same-document navigation.
The bridge coalesces DOM and resource updates, deduplicates candidates by URL,
and clears stale candidates when the route changes. A trusted play event also
schedules bounded retries for sources that appear late. Candidate association
is conservative on pages with multiple players. A count of several candidates
does not necessarily mean there are several distinct on-screen videos; a
single player can expose several renditions.

## Handoff order

1. **Select the target.** Resolve the candidate to a usable video surface on
   the visible tab. At most three eligible sources for that target are tried;
   the picker only retries other sources in the selected rendition group
   when they are tied to the same anchor.
2. **Prepare a replacement silently.** Open the source in a fresh, muted
   `media_kit` player and use software video decoding for web handoffs. The
   handoff can use a validated WebView User-Agent and a strict-origin referrer:
   same-origin requests keep the document URL without its fragment;
   cross-origin requests get only the document origin; HTTPS-to-HTTP gets
   no referrer. Native playback does not inherit the browser session. Wait
   for an actual rendered frame, not just metadata, then pause the prepared
   replacement. Timeouts and failed attempts do not stop the site player.
3. **Acquire a playback lock.** Find a small wrapper around the target that
   matches the player footprint without covering nearby page content. Record
   the website's playback position and mute state. Pause and mute media in
   that wrapper and require acknowledgement from relevant child frames.
   During handoff the lock suppresses attempts by the targeted media to
   start or unmute. If the lock cannot be confirmed, do not start the
   replacement.
4. **Replace in place.** Once the lock succeeds, hide the original surface
   and make it inert without changing its layout. Draw the Flutter player
   over the viewport-relative rectangle and keep it aligned as the page
   scrolls or resizes. Resume at the site's position where supported, or
   use the existing bookmark for the same source and page. The webpage and
   address do not change. The replacement decodes independently; it is not
   a skin on the website's player or a custom Chromium media control.
5. **Keep a successful takeover.** If the video surface disappears or
   collapses, hold the previous rectangle for 350 ms. If it is still gone,
   keep the same player in a docked overlay. Reattach only to a unique
   replacement independently linked to the same media source, not to a
   coincidental new player on the page. Recognized replacements must still
   be paused and muted; nested frames must acknowledge a fresh lock after
   replacement or reload. If the lock cannot be confirmed, or the target
   becomes protected, relinquish the takeover rather than risk dual playback.
6. **Recover in place.** A native playback error gives the existing stream a
   brief chance to keep progressing. Ordinary buffering and end of video do
   not trigger recovery. Otherwise P4Player opens the same source with a
   fresh muted decoder up to three times, with increasing delays. It
   preserves the last known seekable position, volume, rate, and pause
   intent; a non-seekable stream may rejoin live. After failure it keeps
   the player and shows **Retry** and **Refresh page**. A refreshed document
   can discover a fresh playback URL; retry alone does not renew links.
7. **Restore or discard.** Closing the inline player restores the site's
   controls and mute state. A lost lock can resume the site only if it was
   playing before takeover and the native player confirms it stopped.
   Navigating or closing cancels old retry work. Background tabs pause and
   do not start new attempts; reclaiming a tab discards its takeover.

The browser shows opening, handoff, and failure messages as compact,
translucent overlays on both platforms. They do not resize the WebView;
only their action buttons intercept input. The original page
remains visible and can still be scrolled behind the notice.

## What to verify when changing this behavior

- Distinguish missing candidate, wrong or missing anchor, no native first
  frame, failure to stop the website player, and loss of the lock after
  mounting. Log the stage, not signed URLs, query tokens, raw headers, or
  browser data.
- Cover dynamic insertion/open shadow roots, iframe routing where relevant,
  multi-player or preroll pages, and SPA navigation/back/forward/refresh.
  Confirm that a rejected or protected source leaves the original player
  intact.
- For successful playback, check the original address stays put, the
  native picture and controls appear, pause/seek work, and the original
  media is paused and muted. Check restoration and report which platform
  was actually run. A synthetic bridge fixture does not prove that a
  live stream is decodable.
- Run `flutter test` for bridge and other unit tests and use
  [`integration_test/embedded_browser_test.dart`](../integration_test/embedded_browser_test.dart)
  on the relevant platform. Use synthetic fixtures for normal tests. Only
  explicitly approved, publisher-authorized public URLs belong in opt-in
  tests. Keep private URLs, captures, and diagnostic logs out of Git.
- Run `sticky_browser_takeover_test.dart` on a native WebView for target
  removal, docking, exact-source reattachment, and navigation. Run
  `native_browser_recovery_test.dart` on Windows with FFmpeg on PATH and
  `--dart-define=P4PLAYER_NATIVE_RECOVERY_TEST=true`. The latter generates
  a local clip, forces a native reconnect to a loopback HTTP 503, and checks
  bounded retries plus both manual and automatic recovery. It is not a
  blanket test for stalled connections whose decoder never emits an error.

### Opt-in public-site regression

Run the [publisher-hosted test suite](../integration_test/public_web_video_test.dart)
separately from ordinary tests. It exercises real WebView discovery and native
playback on official MDN, hls.js/Mux, and DASH-IF demos, without vendoring media.
The test cases record the exact, approved URLs and expected media identity:

```sh
flutter test integration_test/public_web_video_test.dart -d windows --dart-define=P4PLAYER_PUBLIC_WEB_TESTS=true
```

The packaged Chrome version of [FetchV](https://fetchv.net/) was reviewed
statically for this change. Its browser-extension response events and
response-header classification are separate from recording via MSE hooks and
MediaRecorder. P4Player borrows the signal, not the extension code, request
privileges, or recorder. Browser credentials, protected buffers, and videos
that are only playable in the website remain outside native takeover.

### Android emulator rendering

If an Android emulator shows moving playback time but a black video surface,
first try a known-good standalone video in the same emulator. An EGL context
failure there is not evidence that WebView discovery or takeover is broken.
Check `adb logcat` for `EGL_BAD_ATTRIBUTE`.

To verify playback on an affected Android emulator, run an emulator-only build:

```sh
flutter run -d <emulator-id> --dart-define=P4PLAYER_EMULATOR_VIDEO=true
```

This uses `mediacodec_embed` with `mediacodec` so the decoder can output to the
Android surface without mpv's failing EGL path. This test mode changes the
video output path, not media discovery, the handoff lock, or restoration.
Leave the flag off for phone builds. An Android 35 x86-64 emulator with the
`swangle` graphics mode was verified to show moving video after a real inline
handoff and to leave the original video paused and muted. Compare actual
frames, not merely progress or the replacement player's controls. See the
[upstream media_kit report](https://github.com/media-kit/media-kit/issues/1343).

The four public takeovers were also verified on an Android 35 x86-64
emulator under KVM, with `-gpu swangle` and direct connectivity to the test
CDNs. Use the same build with the OpenGL/Skia Flutter backend for this
emulator configuration:

```sh
flutter test integration_test/public_web_video_test.dart -d <emulator-id> --dart-define=P4PLAYER_PUBLIC_WEB_TESTS=true --dart-define=P4PLAYER_EMULATOR_VIDEO=true --no-enable-impeller
```

All four passed the takeover, seek, and restoration assertions. Screen
captures of the middle of the native video surface after seeking confirmed
non-black, changing frames for direct video, HLS, segmented DASH, and
manifest-free fragmented MP4. Use this extra screen check on graphics
configurations that report video dimensions but display a black surface.

### Browser tabs after restart

P4Player locally saves each tab's workspace history and the WebView's
URL history at its current Back/Forward position. An inactive restored
tab has no running WebView until selected. It then loads its current
URL using the existing isolated browser profile. This is URL-based
restoration, not serialization of the WebView or player: form contents,
live page state and active takeovers are not replayed. A local WebView
regression reopens a workspace with two independent browser histories,
verifies no background page is loaded on startup, and navigates both
restored Back/Forward stacks.

### Metadata captured for favorites

When the browser has identified the video, P4Player ranks title candidates
by their relationship to that video, not by their language or site. A
schema.org VideoObject matched to the actual media or embed URL ranks
highest. A dedicated figure caption or scoped heading outranks broad
page metadata and player-control labels. Independent source types that
agree provide extra evidence; repeated aliases of the same type do not.
Page-wide metadata is only considered in an unambiguous single-media
scope, and a publisher suffix is trimmed only if it matches an explicit
site-name declaration. Short titles are allowed. An accessibility-only
label or a bare tab title is not enough on its own.

Pages sometimes leave the visible heading empty but keep a better title
inside the same inline data record that identifies the video. The bridge
also reads small JSON objects or whole-script assignments whose right-hand
side is valid JSON. It never evaluates the script. A record must match
the media URL and agree with publisher title or description text. If only
its page URL matches, it must sit in the video's own single-media container
and agree with both kinds of publisher text. This provides an independent
path for inline configurations without depending on a site name, variable
name, or known video platform.


Outer-page and child-frame metadata are compared with the same ranking
during handoff, so an embed's control label does not erase a useful
article title. Without a sufficiently supported title the inline player
shows "Untitled video". These rules are heuristic: a page with no usable
title evidence will stay untitled, and titles of poorly marked-up content
may still be ambiguous. Context is collected separately from relevant
paragraphs, captions and publisher descriptions, excluding navigation,
related links and marked advertising when identifiable.
Decoder dimensions and duration take precedence.
Starring saves a small local playback frame, or caches an available publisher
poster when frame capture is unavailable. Search uses the
stored title and context; it does not send them to a service.

The local WebView regression covers a named outer article around a generic
iframe player, separate titles and a missing title on one multi-video page,
an exact media URL match in a later JSON-LD script, and a declared site
suffix. It uses no third-party pages or media downloads.

### Source map

- [`browser_video_bridge.dart`](../lib/browser_video_bridge.dart),
  [`browser_shadow_media_script.dart`](../lib/browser_shadow_media_script.dart),
  and [`browser_video_buttons_script.dart`](../lib/browser_video_buttons_script.dart):
  discovery, frame messages, anchors, and per-video buttons.
- [`browser_manifest_probe_script.dart`](../lib/browser_manifest_probe_script.dart):
  bounded HLS/DASH probing and single-file DASH track selection.
- [rowser_mp4_probe_script.dart](../lib/browser_mp4_probe_script.dart):
  bounded MP4 prefix verification for manifest-free MSE playback.
- [`browser_dash_projection_script.dart`](../lib/browser_dash_projection_script.dart)
  and [`browser_segmented_dash.dart`](../lib/browser_segmented_dash.dart):
  narrow DASH rendition selection, native validation, and temporary manifest.
- [`embedded_browser.dart`](../lib/embedded_browser.dart) and
  [`browser_media_takeover_script.dart`](../lib/browser_media_takeover_script.dart):
  attempt selection, playback lock, inline placement, and restoration.
- [`player_screen.dart`](../lib/player_screen.dart) and
  [`browser_playback_probe.dart`](../lib/browser_playback_probe.dart):
  native playback preparation, first-frame gate, and start/stop.

## Reopening a synchronized favorite

A synchronized favorite can contain a portable native candidate and its
source page. The client tries the native candidate only after the user
opens the favorite. A first-frame failure is bounded and replaces the
failed entry with the source page rather than adding a broken Back step.
No original browser request credentials are replayed during this attempt.
A page-only favorite goes straight to the source page and uses the usual
discovery and handoff flow. The saved marker uses the library video ID and
playback evidence, not a rotating stream URL or the page URL alone.
Unrelated videos on a multi-video page are not automatically marked saved.

Coverage includes synthetic credential rejection cases, exact and
scoped favorite matching, navigation replacement, and a native HTTP failure
fixture that checks no authentication or referrer headers are replayed.
