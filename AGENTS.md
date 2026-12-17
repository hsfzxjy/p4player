# Agent instructions

Check Git status and recent commits before editing.

## Product goal and design decisions

Web video players vary from site to site, and many are awkward to use.
P4player should give users one familiar, customizable playback experience
across as much of the web as it can reliably support.

When requirements leave room for design judgment, use this goal to decide
whether a feature is worth building and how to design it. Prefer changes
that broaden reliable coverage, improve playback or controls, or remove
friction across many sites. Give lower priority to features that do not
advance that experience. Solve common problems at the mechanism level
rather than adding site-specific shortcuts; validate across different
player and page patterns.

## UI and UX principles

- **Pages first.** Tabs host web pages, local videos, and internal pages
  such as Home, Settings, Favorites, and future playlists. Use `p4p://`
  for internal pages and `file://` for local videos. Keep page types
  extensible rather than treating them as a closed enum.
- **Same behavior, platform-appropriate layout.** On Windows, put a
  compact tab strip in the custom title bar, followed by the address row
  and content. Put the new-tab and overflow controls after the last
  visible tab, and leave room to drag the window. On Android, put the
  address row at the top and Back, Forward, Tabs, Settings, and Home in
  the bottom bar. Where platform capabilities differ, prove the behavior
  on Windows first when needed, then bring Android to parity.
- **Compact, not hidden.** Remove borders, dividers, arrowheads, and
  spacing that do not convey information. Keep controls visibly
  actionable and menus attached to their trigger row. Use a borderless
  video icon with a count badge for Play Here and keep its picker compact.
- **Make navigation predictable.** Select the whole address on focus.
  On Android, show the page title when the field is idle and keep a
  subtle editable-field cue. Number tab-list rows; show title and URL
  on separate, non-wrapping lines. Put a dashed add-tab row at the end
  and scroll the list at a bounded height. On Android, open the list
  just above the bottom bar with square corners and full screen width.
- **Take over playback in place.** Keep the user on the original page
  and preserve the site's poster and pre-play choices. After a genuine
  handoff, replace the site's playback controls with P4player's and
  prevent simultaneous playback. Offer a manual action beside each
  eligible video. Show only current-page candidates in Play Here.
  For detected DRM, show a non-interactive `DRM` badge and leave the
  original player alone. Do not present a skin over the website player
  as successful takeover.
- **Make playback responsive and customizable.** Use Bilibili as a
  reference for keyboard, mouse, touch, and seeking behavior, not just
  styling. Stream without waiting for the full download, support
  seeking when the source allows it, show throughput while buffering,
  and mark buffered ranges where available. On Android, match
  fullscreen orientation to the video and support both landscape
  directions for landscape video.
- **Centralize settings.** Group existing and new settings by purpose
  on both platforms. Use day mode by default and offer a persistent
  night mode. Disabling animations must remove transitions, including
  delays caused by showing or hiding playback controls.
- **Keep state without keeping every resource alive.** Release inactive
  tab resources as appropriate without closing tabs; restore the page
  or playback position when possible. Keep the embedded WebView's
  profile, cookies, cache, and history separate from other browsers.

## Tracking

- Write all project documentation, logs, records, and commit messages in English.
- Keep this root `AGENTS.md` tracked. Put all other agent-authored working documents, design notes, plans, logs, progress records, and handoff notes under the root `_private/` directory. This does not apply to tracked project documentation such as the root README, the license, or the web video takeover reference.
- Ensure `/_private/` is in the local `.git/info/exclude` before writing or staging work. This setting is not copied to new checkouts; restore it there before creating local records. Do not put this rule in a tracked `.gitignore`, force-add private files, or commit them. Review the staged paths before every commit.
- Preserve the repository's SHA-256 Git object format and AGPL-3.0-only license.

## Engineering

- Keep [the web video takeover reference](docs/web-video-takeover.md) current. Update it in the same change whenever video discovery, source selection, playback handoff, restoration, or unsupported cases change. Record the scenario, mechanism, limitations, and verification without committing private test URLs, credentials, or diagnostic logs. Only explicitly approved, publisher-authorized public URLs may be tracked in opt-in regression tests.

- Proactively record progress and design ideas under `_private/`, such that other agents can safely recover from agent interruption.
- Design ideas made by agents must be documented with easy-to-understand English for a human to review.
- Make a focused Git commit whenever the feature you are implementing reaches a coherent, verified, commit-ready boundary. Leave unrelated changes out of the commit.
- Any commits made by agents must be annotated by `(agent)` in the second line of commit message, in order to distinguish those from humans.
- Make the minimal change needed for the task. Do not refactor unrelated code, unless requested.
- Do not add backward-compatibility shims, fallback layers, or speculative abstractions unless requested.
- Reuse existing utilities first; prefer standard library/native APIs over new dependencies.
- Do not add unnecessary tests, docstrings, or config knobs.
- Stop and ask before expanding scope or changing public APIs.

- Keep source files focused on one responsibility. Separate playback UI, input, persistence, and app startup when they change independently.
- Never stage or commit generated binaries, APKs, build directories, or other local build output.
