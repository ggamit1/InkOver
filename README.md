# ScreenInklet · Screen annotation for macOS

ScreenInklet is an open-source macOS menu bar app that lets you draw directly on your Mac screen during presentations, live coding demos, and lessons. Highlight code, point out parts of an interface, or sketch an idea on a separate drawing board.

## Get ScreenInklet for macOS

[Download ScreenInklet 0.3.0](Distribution/ScreenInklet-0.3.0.dmg) for Apple silicon and Intel Macs running **macOS 14 Sonoma or later**. You can also [build from source](#build-and-run).

## Screen annotation tools

- **Draw over open apps** with a pen, highlighter, arrows, lines, shapes, and text. Use Pointer mode to interact with an app while your marks stay visible.
- **Sketch on a full-screen whiteboard or dark board.**
- **Highlight your cursor** with an adjustable ring, even when annotation is off.
- **Start from the menu bar or a global keyboard shortcut** and drag the floating toolbar anywhere across your displays.
- **Clear temporary ink automatically** or copy a screenshot of the annotated display to the clipboard.

## Annotate

Open the [interactive walkthrough](https://ggamit1.github.io/InkOver/tutorial.html) for a visual tour and a practice canvas. For offline use, keep [tutorial.html](tutorial.html) and [tutorial-assets](tutorial-assets) together.

1. Move the pointer to the display you want to mark up. Press **Control–Option–Command–I** or choose **Start Annotation** from the ScreenInklet menu bar icon.
2. Choose **Pen**, **Highlighter**, **Line**, **Arrow**, **Rectangle**, or **Oval**, then drag on the display. Set the ink color and width from the toolbar. Drag the toolbar by its handle. ScreenInklet remembers where you leave it. Use **Toolbar Position** in the menu bar to pick an edge or reset to the selected edge. Left and Right use two columns, while Top and Bottom use a horizontal row. Scroll the tool strip on smaller displays.
3. For a text label, select **Text**, choose a size, and click where the label should appear. Type and press **Return** to place it or **Escape** to cancel typing.
4. Select **Move** and drag an existing shape, stroke, or label to reposition it. Drag **Eraser** over marks to remove them. Use **Undo** (**⌘Z**), **Redo** (**⇧⌘Z**), or **Clear**. Each move, eraser gesture, or clear operation can be undone as one step.
5. Select **Pointer** to use the underlying app while keeping your screen marks and toolbar visible. Select a drawing tool to continue annotating. From **Board**, Pointer returns to the screen canvas and saves the board for the current session.
6. Click **Hide** to hide just the toolbar. On the board, click **Show Toolbar** at the bottom or press **Tab** to bring it back. During screen annotation, choose **Show Toolbar** from the ScreenInklet menu. Click **Done** or use the global shortcut to end annotation. **Escape** also exits while using a drawing tool. Starting annotation again restores any remaining marks for that display and canvas during the current session.
7. **Auto-Clear** is on by default. It applies only to marks you add while it's on: each one has a soft halo and an occasional sheen to show it’s temporary, then fades out 3 seconds after you finish adding or moving it. Turning Auto-Clear on never clears marks that are already on screen, and turning it off keeps new marks until you remove them. Toggle Auto-Clear in the toolbar or change the delay in **Settings**. Use **Undo** to recover a mark that faded.
8. Hover over the camera icon to see **Screenshot**. Click it to copy the annotated display to the clipboard, then paste it with **⌘V**. macOS may ask for screen recording permission the first time.

Use **Board** to switch between screen annotations and the full-screen drawing board. The board toolbar starts at the bottom and remembers its position separately from the screen toolbar. Open **Options** beside **Board** to choose a **Dark** or **White** background. Toggle **Ring** from the toolbar or menu bar to highlight the pointer during normal use. Set its color and diameter in **Settings**. If macOS rejects the global shortcut, the menu shows the error and **Start Annotation** remains available.

ScreenInklet stores preferences locally and keeps drawings in memory for the current session.

## Build and run

ScreenInklet uses SwiftUI for its controls and AppKit and Core Graphics for its screen overlays. The toolbar has a blue-violet glow and uses native Liquid Glass on macOS 26 and later when built with the macOS 26 SDK or newer. Earlier versions use tinted frosted glass.

Open [InkOver.xcodeproj](InkOver.xcodeproj) in Xcode 16 or later, select the **ScreenInklet** scheme, and press **⌘R**. The deployment target is macOS 14.0.

You can also use the Xcode Command Line Tools to build and run an ad hoc signed, sandboxed app:

```sh
./scripts/build.sh
open .build/ScreenInklet.app
```

## Beta verification

The local build is for testing. Before distribution, use the [acceptance matrix in the build plan](plan.md#acceptance-test-matrix) to verify macOS 14, mixed-scale and repositioned monitors, a mid-stroke disconnect, Spaces, full-screen apps, and Stage Manager. In Zoom and Meet, compare what a remote viewer can see in entire-display and single-window sharing.

The Xcode project uses local signing. Configure an Apple Developer team, a registered bundle identifier, and distribution signing for a store archive.

## License

ScreenInklet is licensed under the [GNU General Public License v3.0](https://github.com/ggamit1/InkOver/blob/main/LICENSE).
