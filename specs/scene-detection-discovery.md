# Make scene detection easier to find

Accepted · December 3, 2026 · [Completed plan](../docs/sessions/_archive/2026-12-03_SCENE_DISCOVERY_PLAN.md)

## Problem

Someone opening a recording to find scene cuts sees a mode named **Ranges**. They have to guess which mode to open, then look below the manual boundary controls to find **Detect scenes**. While checking the published app, the user also saw the picture and footer advance to 13 and 28 seconds while the orange thumbnail outline and the strip counter stayed at frame 0.

## Proposed solution

Label the third mode **Scenes & Ranges**. Put **Detect scenes** first in that inspector, immediately below the mode selector, with scan progress, cancellation and result feedback in the same place. Keep the range list and first/last frame controls available for reviewing a suggestion or marking a range by hand. Opening a clip or choosing the mode leaves the user in control of when to scan.

The intended journey is to open a recording, identify the scene mode by its label, detect cuts, review or adjust the suggested ranges, then export stills from the chosen ranges to a folder.

## Acceptance criteria

| Given | When | Observable result |
|---|---|---|
| A clip is loaded in Interval or Manual | I look at the mode selector | I can see the full **Scenes & Ranges** label, including at the inspector’s 320-point minimum width. |
| I choose Scenes & Ranges | I look immediately below the mode selector | Detect scenes is the first action, visible without scrolling. With no clip or while indexing, its disabled state and the nearby status explain what is needed. Once ready, one click starts a scan. |
| A scan starts | I wait, cancel, or replace the clip | Progress and Cancel occupy the scan area. Completion or cancellation is clear. A replacement clip receives only its own results. |
| The 20-frame cut fixture is loaded | I detect scenes, select both suggestions, set Every to 4, and export PNGs to an empty folder | The list shows 0–9 and 10–19. The preview predicts six. The two scene folders contain frames 0, 4, 8 and 10, 14, 18 respectively. Selecting one range lets me inspect and adjust its endpoints. Manual marking is also available before scanning. |
| The numbered 1 fps clip is paused at every-frame zoom | I click thumbnail 13, click 27, then click 0 | After each seek settles, the player image, footer time, strip counter and orange outline agree on the selected frame. |
| The same clip is paused | I scrub the player to 13 seconds, play briefly and pause, then seek backward | The outline and strip counter follow the displayed position in both directions. Repeat in Interval (the reported mode) and the scene mode. Check 27 as the last source frame and record the 28-second duration endpoint separately. |

## Technical considerations

Reuse the existing mode selector and its binding to `ExtractionTab.ranges` in `RightPaneView.modeSection`. Reorder the existing AppKit-backed scan control in `RangeInspector`; its action already calls `detectScenes()`. The strip outline and strip readout observe player time separately. Record both alongside the footer, which advanced in the published-app screenshots.

The December 2 build passed a seek check on a different clip after the observer lifetime was corrected. The user’s exact low-frame-rate sequence still needs a baseline on that build. [Prior acceptance](../docs/validation/range-export/acceptance/README.md)

## Scope and open question

This change covers discovery of the existing hard-cut detector and verification of the selector. Detector tuning, continuous thumbnail drag selection and publishing a new release are separate work. Whether the selector still sticks in the development build determines whether a code repair is needed.
