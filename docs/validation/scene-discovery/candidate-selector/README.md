# Combined candidate selector observations

On December 3, 2026, the candidate ran with the numbered clip in the AppAtlas account. Its executable path was `/Users/Shared/Atlas/Open/200b350548b7d4fca1c9bed27d6f3e3c19c03437a00956ca/Stills From Video.app/Contents/MacOS/Stills From Video` (PID 10704). SHA-256 was `4cb7e9b18d6b5c6a884f96bda2cae17d6b3e402bcc407ba27a5cdaec0ed9ddb7` for the executable and `0a857d2ca593134d820ae6078674b6e8ff853edf889277f47c6d55e640909904` for the Debug library. The [baseline procedure](../baseline/README.md) gives the same input positions.

The values are **picture / footer seconds / strip frame / outlined cell**. The strip timecode matched the footer throughout. Atlas waited for the expected strip frame and an additional 750 ms before taking each screenshot. The picture column comes from the eight binary blocks at the top left of the player image.

| Gesture | Interval | Scenes & Ranges |
| --- | --- | --- |
| Click thumbnail 13 | [13 / 13 / 13 / 13](interval-click13.png) | [13 / 13 / 13 / 13](ranges-click13.png) |
| Click thumbnail 27 | [27 / 27 / 27 / 27](interval-click27.png) | [27 / 27 / 27 / 27](ranges-click27.png) |
| Click thumbnail 0 | [0 / 0 / 0 / 0](interval-click0.png) | [0 / 0 / 0 / 0](ranges-click0.png) |
| Drag the native timeline to 13 seconds | [13 / 13 / 13 / 13](interval-scrub13.png) | [13 / 13 / 13 / 13](ranges-scrub13.png) |
| Play briefly and pause at strip frame 16 | [14 / 16 / 16 / 16](interval-play-pause.png) | [16 / 16 / 16 / 16](ranges-play-pause.png) |
| Seek backward into frame 5 on the native timeline | [5 / 5 / 5 / 5](interval-backward.png) | [5 / 5 / 5 / 5](ranges-backward.png) |
| Jump from frame 5 to the 28-second duration endpoint | [5 / 28 / 27 / 27](interval-end28.png) | [5 / 28 / 27 / 27](ranges-end28.png) |
| Play forward from frame 27 to the duration endpoint | [27 / 28 / 27 / 27](interval-play-end28.png) | — |

The app selected the correct cells when seeking forward and backward. The native player retained an earlier picture at a direct jump to the duration endpoint and in one play/pause capture. Direct acceptance should check those pictures on the user's display. The app closed and its fixture copy was removed.
