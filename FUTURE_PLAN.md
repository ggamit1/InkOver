# ScreenInklet future plan

ScreenInklet already supports screen annotation, a drawing board, a cursor ring, movable marks, and temporary ink. The proposed priorities below build on the [original build plan](plan.md). The order is provisional, with no release dates assigned.

## Upcoming features

### AI-assisted shape recognition

Draw a rough circle with **Pen** and lift the pen or release the mouse. ScreenInklet turns the stroke into a smooth circle in place, without requiring a switch to the Oval tool.

- [ ] Add an **Auto Shapes** toggle to Pen options for both screen annotation and the drawing board.
- [ ] Start with circles. Use on-device recognition to distinguish a roughly circular stroke from an intentional oval, handwriting, or a doodle. Keep the original stroke when the match is uncertain.
- [ ] Preserve the stroke’s center, approximate size, color, width, and Auto-Clear timing. Let **Undo** restore the freehand stroke and **Redo** restore the circle.
- [ ] Extend recognition to straight lines, arrows, rectangles, and triangles.

**Acceptance check** — Circle a word with Pen. The corrected circle should still surround the word. Press ⌘Z to recover the original stroke. Turn off Auto Shapes and confirm a rough circle stays freehand.

### More fonts and text background colors

Give each text label its own style. For example, use a monospaced font for code and black text on a yellow background for a callout.

- [ ] Add a font picker to **Text** with system, serif, rounded, and monospaced choices alongside the existing size controls.
- [ ] Let users choose the text color and label background color independently, including a **Transparent** background. Leave the board background unchanged.
- [ ] Preview the style while typing. Allow users to restyle a selected label without changing other labels.

**Acceptance check** — Place two labels with different fonts and backgrounds. Change one background to Transparent and verify the other label keeps its style. Repeat on the screen, white board, and dark board.

### Save and reopen drawing boards

Prepare a diagram before a lesson, quit ScreenInklet, and reopen it later with each mark still editable.

- [ ] Add **Save Board**, **Save Board As…**, and **Open Board…** to Board options. Let users choose a local file and save a separate copy for another lesson.
- [ ] Preserve the board background, canvas dimensions, and drawing order. Keep strokes, shapes, and text as individual marks with their original positions, colors, and widths. Restore each label’s font, size, and background color.
- [ ] Exclude temporary ink and screen annotations from the file. Explain this in the save dialog so users know what will reopen.
- [ ] Fit the board to a different display without stretching or cropping the drawing.
- [ ] Offer Save, Discard, and Cancel before replacing an edited board. If opening a file fails, keep the current board intact.

**Acceptance check** — Draw a diagram with a permanent arrow, a text label, and a temporary highlight. Save it, quit, and reopen it on a smaller display. Confirm the whole diagram fits, the highlight is gone, and the arrow can be moved and its move undone. Save a copy and verify the original stays unchanged.

### Spotlight

Let a presenter draw attention to one part of the screen while continuing to click, scroll, and type in the underlying app.

- [ ] Add a Spotlight toggle with adjustable radius and background dimming. Keep the cursor ring independently configurable.
- [ ] Follow the pointer across displays with different scales. Remove dimming immediately when Spotlight is disabled or the active display disconnects.
- [ ] Check the effect from a viewer's device during a screen share. Document which sharing modes show the spotlight.

## Next release checklist

### Make temporary ink predictable

- [ ] Update the [interactive tutorial](tutorial.html) so Auto-Clear applies only to marks created while it is on. Show the same visual cue and fade as the Mac app.
- [ ] Add a regression test for mixed ink. With Auto-Clear off, draw a rectangle. Turn it on, draw an arrow, then turn it off again. After the delay, the rectangle should remain and the arrow should fade. Undo should bring the arrow back.
- [ ] Test moving a temporary mark just before it fades. Its timer should restart when the drag ends. Repeat on the board and confirm the screen annotations stay in place.

### Make releases repeatable

- [ ] Add a packaging script that builds for Apple silicon and Intel, signs the app, creates a DMG with an Applications shortcut, and verifies the mounted copy.
- [ ] Use one version number for the app, Xcode project, DMG filename, [README](README.md), and tutorial download link. Check that both links resolve to the intended DMG before publishing.
- [ ] Run the [acceptance test matrix](plan.md#acceptance-test-matrix) on a clean installation. Record what a remote viewer sees in Zoom and Google Meet for both window and display sharing.

## Explore after Spotlight

| Idea | First experiment | Decision |
| --- | --- | --- |
| Magnifier | Prototype a cursor-following lens with ScreenCaptureKit. Exclude the lens from capture and test denied permission during a call. | Continue if text stays readable, the lens never captures itself, and annotation still works without capture access. |
| Apple Pencil input | Try a lesson using Sidecar. Check stroke alignment, latency, and what the audience sees. | Consider a dedicated iPad companion only if the trial reveals a specific gap. Record that gap before planning pairing and reconnection. |
