# Wave 6 selector observations

On December 3, 2026, the preserved Debug app ran in the hidden AppAtlas account with the [28-frame, 1 fps fixture](../../v1.0-dmg-smoke/tagged-source/numbered.mp4). The running executable was `/Users/Shared/Atlas/Open/e2d342a62417d4acf9ad915faef03586eb579646759d4fde/Stills From Video.app/Contents/MacOS/Stills From Video` (PID 4851). Both running binary hashes matched the [Wave 6 record](../../range-export/acceptance/README.md).

The player image contains its frame number in eight black-and-white blocks, least significant bit first. The table gives **picture / footer seconds / strip frame / outlined cell**. The strip timecode matched the footer in every recorded state. The seven-column grid starts with frame 0 at top left. The extra fifth row in this build contains only cell 28.

| Gesture | Interval | Ranges |
| --- | --- | --- |
| Click thumbnail 13 | [13 / 13 / 13 / 13](interval-click13.png) | [13 / 13 / 13 / 13](ranges-click13.png) |
| Click thumbnail 27 | [27 / 27 / 27 / 27](interval-click27.png) | [27 / 27 / 27 / 27](ranges-click27.png) |
| Click thumbnail 0 | [0 / 0 / 0 / 0](interval-click0.png) | [0 / 0 / 0 / 0](ranges-click0.png) |
| Drag native playhead from 0 to 13 seconds | [13 / 13 / 13 / 13](interval-scrub13.png) | [13 / 13 / 13 / 13](ranges-scrub13.png) |
| Play briefly, then pause when the counter reaches 16 | [15 / 16 / 16 / 16](interval-play-pause.png) | [16 / 16 / 16 / 16](ranges-play-pause.png) |
| Seek backward on the native timeline between 5 and 6 seconds | [5 / 6 / 6 / 6](interval-backward.png) | [5 / 6 / 5 / 6](ranges-backward.png) |
| Click the 28-second duration endpoint | [27 / 28 / 28 / 28](interval-end28.png) | [16 / 28 / 27 / 28](ranges-end28.png) |

The reported stuck-at-zero selector did not recur in the helper. The backward seek exposed a repeatable rounding error. The Ranges endpoint screenshot captured picture 16, and the final settled picture was unverified in that run. The app closed and the fixture copy was removed.

## Input positions

The app window occupied display coordinates (266, 156) with size 980 × 620. Set Interval and use the minimum thumbnail size on this 1 fps clip. Resize the horizontal divider until all four rows fit, as shown in the [layout](interval-layout.png). The following coordinates are display points.

| Action | Display points |
| --- | --- |
| Click cells 13, 27 and 0 | (698, 544), (698, 613), (332, 508) |
| Drag the native timeline to 13 | Show controls by moving to (375, 437), then drag to (498, 437) |
| Play and pause | (286, 474), twice, with a wait for the strip's frame 16 between clicks |
| Seek backward and then to the endpoint | Show the native transport and click (425, 437), then (635, 437) |

For a different window layout, derive cell centers from the screenshot and timeline positions from the native player's zero and duration marks.
