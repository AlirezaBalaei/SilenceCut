# SilenceCut

A simple video editor for **macOS** and **Android** that removes the silent parts of a video in one click.

- Layers, with a picture strip and an **audio bar** under every clip so you can see where the talking is
- **Remove silent parts** of a clip or a whole layer, keeping a margin of silence before and after speech (set in Settings)
- **Split**, move, trim and delete parts; **close gaps** one at a time or all at once in a layer
- **One-click export** that keeps the original video's settings: codec, resolution, frame rate, bitrate, rotation and audio format

## Download

Get the latest version from the [Releases page](https://github.com/AlirezaBalaei/SilenceCut/releases).

**Mac** (macOS 14 or later): download `SilenceCut-mac.zip`, unzip it and drag `SilenceCut.app` to Applications.
The app isn't notarized by Apple, so the first time, right-click it and choose **Open**, then **Open** again.

**Android** (Android 10 or later): download `SilenceCut.apk` on your phone and tap it.
Allow "Install unknown apps" for your browser or file manager when asked.

## Mac

Build with the Xcode Command Line Tools: `./build.sh` creates `build/SilenceCut.app`, `./build.sh --install` copies it to /Applications.

| Action | How |
|---|---|
| Import | ⌘I, toolbar, or drop files on the window / timeline / Dock icon |
| Remove silence | Right-click a clip or a layer header → Remove Silent Parts (⇧⌘R for selection/all) |
| Split | S (or ⌘B), or the scissors button. Splits selected clips, or every clip under the playhead |
| Move | Drag clips left/right or to another layer (drop below the last layer to create one) |
| Trim | Drag a clip's left/right edge |
| Delete | ⌫ (⇧⌫ closes the gap) |
| Play / step | Space, ← / → (⇧ for 1 s) |
| Zoom | ⌘= / ⌘- / ⌘0, pinch, or ⌥-scroll |
| Settings | ⌘, — silence threshold, minimum silence, margin before/after speech, close gaps |
| Export | ⌘E — same codec, resolution, frame rate, bitrate, rotation, colour, audio format and container as the first imported video |

## Android

Long-press a clip, a layer name or an empty part of the timeline for the same menus the Mac app shows on right-click.
The bottom toolbar has Import, Split, Silence, Close gaps, Delete, Undo and Redo. Pinch to zoom the timeline.
Exports are saved to **Movies/SilenceCut**.

Build (JDK 17 and the Android SDK needed):

```sh
cd android
./gradlew :app:assembleRelease
```

The APK is written to `android/app/build/outputs/apk/release/`.

## License

[MIT](LICENSE)
