# Ranges and Scene Detection

Choose **Ranges** to export a sequence of stills from part of a video. You can mark the range yourself or ask the app to suggest scenes.

## Find and review scenes

Click **Detect scenes** to look for hard visual cuts. Each suggestion shows a thumbnail and its first and last source frames. If the clip has no cuts, the whole clip appears as one range. Use **Cancel** beside the scan status to stop detection. You can still work with ranges you already have.

Select one row to see its exact first and last frames. The arrow buttons under each preview move that boundary by one source frame. To mark a range yourself, move the playhead to the first frame and click **Mark First**, then move to the last frame and click **Mark Last**. The **I** and **O** keys do the same when the strip has focus.

## Export selected ranges

Click a row to select it. Command-click other rows to add or remove them. Enter a positive whole number in **Every … frames** and check the file count above **Export**.

Counting starts at the first frame of each selected range. A range from frame 10 through frame 19 with an interval of 4 produces frames 10, 14 and 18. Export writes one folder per selected range inside the output folder. Overlapping ranges each receive their own copies of any shared frames.
