# Published v1.0 DMG smoke test

On December 3, 2026 the published StillsFromVideo-1.0.dmg downloaded from GitHub, mounted read-only and installed into the hidden Atlas login. Its size matched the appcast at 7,662,843 bytes. SHA-256 was `7dd80251121707b77c9f2c6b8b16524805d385c87b76417dc13b77f49703752f`. Strict signature verification passed, Gatekeeper accepted the app as Notarized Developer ID, and the DMG's stapled ticket validated.

Launching by name first resolved to the shared Applications copy. That instance was closed in the helper. Opening the installed bundle by its absolute path launched version 1.0 (1000) at `/Users/AppAtlas/Applications/Stills From Video.app/Contents/MacOS/Stills From Video`. The app displayed Interval and Manual. [Release window](release-launch.png)

The helper already had preferences from earlier testing. Opening the numbered movie directly through Launch Services left the player empty. In the native Choose Videos dialog, navigating through the helper home folder selected the disposable QuickTime movie and displayed its preview. The Open button remained disabled in the screenshot and accessibility tree. Atlas refused the disabled click. [Selected movie and disabled Open button](selected-movie.png)

AppAtlas is the separate account used for the install and launch check. Prior helper preferences were present. The outstanding release checks are Interval and Manual exports from the published artifact, comparing preview and on-disk counts. Earlier Debug-build exports are recorded separately.

The app was closed, the temporary install moved aside by Atlas, the byte-verified disposable movie and its directory removed, and the DMG ejected.

## Native chooser comparison

A second run used the same published release with an H.264 MP4 containing 28 numbered frames at one frame per second. The helper owned its input copy. macOS identified it as `public.mpeg-4` conforming to `public.movie`, the file type requested by the running release. In list view the app selected the file, but double-clicking left the chooser open and its Open button disabled. The two disposable output folders contained zero files. [Stills From Video chooser](selected-mp4.png)

QuickTime Player in the same login opened that exact MP4 directly and displayed its first frame. Selecting it in QuickTime’s own native Open dialog also left the Open button disabled. This reproduces the chooser behavior independently of Stills From Video. [QuickTime displaying the movie](quicktime-open.png) · [QuickTime chooser](quicktime-chooser.png)

Atlas 0.1.3 reported native dialogs as unqualified. Its `verify-native` development fixture was absent. Its installed guide identifies an authenticated Screen Sharing session as a condition that can affect native dialogs. Whether connecting one restores the chooser on this Mac still needs testing.

## Export check using the v1.0 source

In AppAtlas a standalone Swift driver compiled from tag `v1.0` (commit `ef9cf50`) loaded the same 28-frame, 1 fps [numbered MP4](tagged-source/numbered.mp4). It used the release view model, its preview count, its normal export action and its PNG writer, with a unique preferences domain and empty output folders. For Manual it called the view model’s time capture method twice. Only the unused WebP encoder was stubbed.

| Mode | Preview | Result on disk |
|---|---:|---|
| Interval, every 10 seconds | 3 | Three PNGs with pixel IDs 0, 10 and 20. [Original files](tagged-source/interval/) |
| Manual, timestamps 0 and 27 seconds | 2 | Two PNGs with pixel IDs 0 and 27. [Original files](tagged-source/manual/) |

The driver checked each folder against the view model’s output URLs and decoded every PNG’s eight-bit frame marker with the ImageIO reader from `scripts/tests/LegacyOutputCheck.swift`. The process exited successfully after both comparisons.

The separately installed, signed DMG app still showed **Open** disabled with this MP4 selected by keyboard. Its end-to-end export check remains open. [Published app’s chooser](release-picker-recheck.png)
