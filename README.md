# Virtual Trackpad

Use hand gestures in your Mac’s camera to point, click, drag, scroll, switch apps, and zoom. The camera preview shows which gesture the app sees. Camera frames are processed on your Mac.

## Install

Requires macOS 13 or later and the [Xcode Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools). If you need the tools, run `xcode-select --install` and finish the macOS installation prompt.

In Terminal, download and run the installer from the [v1.4.0 release](https://github.com/aidenbuildsthings/virtual-trackpad/releases/tag/v1.4.0).

```sh
curl -fL -o vtp-install.sh https://github.com/aidenbuildsthings/virtual-trackpad/releases/download/v1.4.0/install.sh
/bin/bash vtp-install.sh
```

The installer builds Virtual Trackpad on your Mac and places it in `~/Applications`. Start it from Finder or run `~/.local/bin/vtp`. You can also run `vtp` when `~/.local/bin` is on your shell’s `PATH`.

On first launch, allow **Camera** access. Then click **Accessibility Settings** in the preview and enable **Virtual Trackpad** under **Device Control and Data Access** or **Accessibility** to control the pointer. **Practice** works with camera access alone.

## Gestures

Face your palm toward the camera and keep your fingertips in view. Start with one hand. Let your unused fingers rest naturally. Use both hands for zoom.

| Action | Gesture |
| --- | --- |
| Move | Point with your index finger and move your hand. A slight bend is fine. |
| Click | Touch your thumb to your index finger and release. |
| Double-click | Pinch and release your thumb and index finger twice quickly. |
| Right-click | Quickly pinch and release your thumb and middle finger, keeping your index finger up. |
| Drag | Hold a thumb–index pinch until the preview says **Dragging**, move your hand, then release. |
| Scroll | Raise your index and middle fingers and move your hand. Give it a quick flick and stop or relax your fingers to let the page coast. |
| Switch apps | Raise index, middle, and ring with your pinky curled. Flick left or right to cycle through open apps. Pause briefly before the next flick. |
| Back | Raise index and middle, briefly pinch thumb to ring, then release. |
| Forward | Raise index and middle, briefly pinch thumb to pinky, then release. |
| Zoom | Pinch thumb to index on both hands. Keep the pinches held and move your hands apart or together. |
| Reposition | Open your palm and move your hand, then return to pointing. |

Back and Forward use the active app’s navigation shortcuts in Finder, Safari, Chrome, Firefox, Edge, and Brave. Zoom changes in steps in those browsers and Preview.

Choose **Practice** to move a dot, click targets, and see which actions the app recognized. The dot and scroll bar stay inside the preview during practice.

Use **Pointer speed** to adjust tracking from 0.4× to 2×. **Calibrate Pinch** measures your open and closed thumb–index positions and saves the result for future sessions. Follow the two prompts in the preview. Pointer input pauses during calibration.

**Pause Controls** pauses pointer input while you adjust your position. Close the preview, press **Command–Q**, or use **Ctrl–C** in the launching terminal to stop. The app processes camera frames on your Mac and does not save or upload them.

## If pointer control stops after an update

A local rebuild can invalidate macOS’s previous approval. Close the preview. In **System Settings → Privacy & Security → Device Control and Data Access** (called **Accessibility** on some versions), remove the old **Virtual Trackpad** entry, add `~/Applications/Virtual Trackpad.app`, and enable it. Then run `vtp` again.

## Build from a checkout

Run `./install.sh` from the checkout to build and install its source. Run `./build` to build `Virtual Trackpad.zip` for your Mac without installing it.
