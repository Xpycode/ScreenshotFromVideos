# Changelog

## 1.0.1 (build 1010) — unreleased

- Export frames in request order, with one fresh decoder retry for failed frames and accurate partial-failure reporting.
- Exclude the exact clip endpoint from Interval exports and Manual captures.
- Handle valid frame rates below 1 fps safely and display their fractional rate.
- Match exported timestamp burn-in to the preview and filename frame timecode; preserve the millisecond `{seconds}` token.
- Prevent cancelled exports and replaced video loads from overwriting the current job or source state.
- Reject unsafe filename patterns before export and keep collision names inside the selected folder.
- Preserve earlier builds during release preparation and verify artifact identity and public download before publishing an update.

## 1.0 (build 1000) — first release

Turn a video into a folder of stills, ready to drop into a prompt, a bug report or a doc.

- **Two modes:** *Interval* (every N frames or every N seconds) or *Manual* (scrub and capture exact moments).
- **Thumbnail strip scrubber** with zoom; capture the frame under the playhead (Q or M), or copy it full-resolution to the clipboard.
- **Timestamp burn-in** in any corner with adjustable size, previewed live on the player before export.
- **Filename patterns** built from tap-to-insert tokens (`{name}`, `{counter}`, `{timecode}`, `{frame}`, `{seconds}`, `{date}`, `{time}`, …) with chronological numbering so files sort correctly in Finder.
- **PNG, JPG, HEIC and WebP** export with a quality slider (WebP lossless too).
- **Frame-count preview** in the footer, so you know what you'll get before exporting.
- **Honest error reporting:** a missing, read-only or failing output folder is reported instead of silently writing nothing.
- **Light, Dark or Match System** appearance, a built-in Help menu, Send Feedback and Leave a Tip.
- **Automatic updates** via Sparkle.

Requires macOS 15.0 or later.
