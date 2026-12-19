# Using P4Player

## Open a video

Paste a webpage address to open the built-in browser, a recognized direct media URL to open the standalone player, or choose **Open file** for a local video. Local files use `file://` addresses. The start page, settings, and favorites use `p4p://home`, `p4p://settings`, and `p4p://favorites`.

Start a web video with the site's controls. When P4Player can play the source and has confirmed the original player is stopped, it takes over in place. If it doesn't switch automatically, use **Play Here** to select a detected source or, where available, use the **P4P** button next to the video. Closing the inline player restores the site's controls. Fullscreen hides the surrounding app interface.

P4Player's built-in browser keeps cookies, storage, cache, and history separate from Chrome, Edge, and other browsers. It cannot take over every source: DRM-protected videos and streams that require the site's browser session may remain in the site player. See the [takeover reference](web-video-takeover.md) for supported source patterns and troubleshooting.

## Tabs and navigation

- **Windows:** Use the top tab strip. Scroll it or open **Show all tabs** when it fills up. Ctrl+T opens a tab, Ctrl+W closes it, and Ctrl+L focuses the address bar. Ctrl+R or F5 reloads the webpage; Ctrl+Page Up and Ctrl+Page Down cycle through tabs. The space before the window buttons supports dragging, double-clicking to maximize or restore, and right-clicking for the system window menu.
- **Android:** The bottom bar provides Back, Forward, Tabs, Settings, and Home. Use **Tabs** to switch, open, or close tabs. The refresh button inside the address bar reloads the page without opening the keyboard.

On restart, P4Player restores the previous tab order, active tab, and each tab's Back and Forward history. Inactive tabs load when selected. The session stays on this device. Restored media tabs open paused and do not resume their previous playback position.

Switching tabs pauses background playback. P4Player keeps up to two recent inactive media or browser views for up to 45 seconds. Returning to a released local video restores its position, paused. Released webpages reload; P4Player tries to restore scroll and URL history, but the site's live state may be lost.

## Playback controls

In windowed playback, including web videos that P4Player takes over, drag the seek bar between the playback buttons. Fullscreen keeps the seek bar on a separate row. Its top bar shows the video title and a back arrow that exits fullscreen without closing the video.

| Windows | Android |
| --- | --- |
| Space plays or pauses. Left and Right seek five seconds by default. | Tap to show or hide controls. Double-tap left to rewind, center to play or pause, and right to skip forward. |
| Double-click or press F to toggle fullscreen. Escape exits fullscreen. | Drag horizontally to preview a position, then release to seek. |
| Use the mouse wheel or Up and Down to adjust the player volume. M toggles mute. | Swipe vertically on the left for app brightness or on the right for volume. Hold for 2x speed; release to restore the previous speed. |

During playback, controls hide when idle and reappear on hover or tap. In Settings you can change key bindings, wheel behavior, skip distance, and touch actions. Under **Appearance**, switch from the default day theme to night mode or disable **Enable animations** to make interface transitions immediate.

## Favorites

Use the star to save a video. Saving a local video records a reference, not a copy of the file. Favorites work without a server. To search and sync a shared library, see [Connect P4Player to a server](server-connection.md).

Switch to **Compact list view** from the Favorites toolbar to manage several videos at once. Check individual rows, or use **Select all matching favorites** to select editable favorites across all loaded pages of the current search. You can clear the selection, move the selected entries between Favorites and Private favorites, or remove them without deleting video files. Server search results that are not in your device's library cannot be changed from the list. Changes to synced favorites are sent the next time you sync.
