# Scene detection and range export

Approved by the user · December 2, 2026 · [Implementation plan](../docs/sessions/_archive/2026-12-02_SCENE_AND_RANGE_EXPORT_PLAN.md)

## Problem

When reviewing a screen recording, I may want every fifth frame of just the interaction that matters. Today, Interval samples the entire recording and Manual makes me pick each frame. I want to select that interaction once, check its boundaries, and know how many images I will get.

## Proposed solution

Use the same export workflow for a scene suggested by the app and a range I mark myself. Here, a *scene* is a span between suggested visual cuts. A meaningful interaction may span several cuts or contain none, so manual selection should work on its own.

1. Open a video. On the existing thumbnail strip, mark the first and last frames of a range, or choose **Detect scenes** to get suggested ranges. Show a thumbnail and source start/end for each suggestion. Let me preview the boundaries and correct them before export.
2. Select one or more ranges. Enter a positive whole number for **Every X frames**. Start counting at the first frame of each selected range. Show the total number of image files before export.
3. Choose an output folder. Export creates one subfolder per selected scene, including when a single scene is selected. Each manually marked range also gets its own subfolder. Each holds its chronological sequence of stills using the app’s image format, numbering and timestamp options. Timestamps refer to the original video.

## Acceptance criteria

Frame numbers in these examples start at zero. A manually marked last frame is included. At a detected cut, the first frame of the new shot belongs to the new scene.

| Given | When | Then |
|---|---|---|
| I mark frames 12 through 22 | I select every 4th frame and choose PNG | The preview shows 3 stills. Export writes three PNG files showing frames 12, 16 and 20 respectively. |
| I mark a single frame, or a range shorter than the interval | I export | The first frame is written once. An interval of 1 exports every frame through the marked end. |
| A 20-frame test clip has an unmistakable hard cut at frame 10 | I detect scenes and select both with a step of 4 | The preview shows six files. The first scene’s subfolder contains frames 0, 4 and 8. The second contains 10, 14 and 18. Selecting only the second scene produces one subfolder with its three stills. |
| I mark ranges 0–8 and 4–12 | I export both with a step of 4 | The first subfolder contains 0, 4 and 8. The second contains 4, 8 and 12. The preview counts all six files. |
| Detection completes on an uninterrupted shot | I review its scenes | The whole shot is available as one range. I can mark a shorter range myself. |
| Detection misses a cut or proposes a cut during a flash | I mark the desired range manually | I can preview and export that range independently of the suggestions. |
| A scan fails, is cancelled, or I open another video while it runs | The old scan finishes | A failure or cancellation is distinguishable from a completed scan with zero cuts. Results from the previous video cannot appear on the new one. |
| No range is selected or the interval is invalid | I look at Export | Export is unavailable until I select a range and enter a positive whole number. |
| A file cannot be written partway through export | The job finishes | The app reports what was written and what failed. Completed images remain available. |

## Technical considerations

- Resolve selections to source frames once. Preview count, filenames, overlays and export should use that same selection. The existing interval generator uses nominal frame rate and includes the duration endpoint. For variable-frame-rate recordings, sampling every X displayed frames requires real presentation timestamps. Verify this with a numbered variable-frame-rate fixture.
- The sibling MediaKitSceneDetect package is a candidate for finding cuts. Its current detector compares sparse samples and reports the requested sample time. It can miss short shots, and its result type cannot distinguish timeout from a successful empty scan. Treat candidates as approximate until verified against source frames.
- First feasibility check proposed for implementation planning: use one numbered hard-cut fixture, one uninterrupted clip and one representative screen recording with a brief flash. Inspect the first and last images around each known cut. If the detector misses the fixture cut or assigns a neighboring shot’s frame, resolve detection accuracy separately while keeping manual range export usable.
- Reuse the current player, thumbnail strip, inspector, output-folder picker and image writer. Range selection needs an explicit interaction so ordinary click-to-seek and Command-click capture still work. Scan on demand and allow cancellation.

## Scope

- The proposed first version detects hard visual cuts. Fades, semantic scene recognition and automatic selection of a representative still per scene are possible later work.

## Background

The thumbnail-strip plan recorded manual range selection and scene-change detection as deferred ideas. [Archived Phase 5 plan](../docs/sessions/_archive/2026-05-28_PHASE5_PLAN_thumbnail_strip.md)
