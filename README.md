# SilenceCut

A simple video editor for **macOS** and **Android** that removes the silent parts of a video in one click,
plus a **command-line tool** (`silencecut`) so scripts and AI agents can do the same.

- Layers, with a picture strip and an **audio bar** under every clip so you can see where the talking is
- **Remove silent parts** of a clip or a whole layer, keeping a margin of silence before and after speech (set in Settings)
- **Split**, move, trim and delete parts; **close gaps** one at a time or all at once in a layer
- **One-click export** that keeps the original video's settings: codec, resolution, frame rate, bitrate, rotation and audio format
- **MKV, WebM and other containers macOS can't play** open too: they are converted once with ffmpeg and edited like any other file

## Download

Get the latest version from the [Releases page](https://github.com/AlirezaBalaei/SilenceCut/releases).

**Mac** (macOS 14 or later): download `SilenceCut-mac.zip`, unzip it and drag `SilenceCut.app` to Applications.
The app isn't notarized by Apple, so the first time, right-click it and choose **Open**, then **Open** again.

**Android** (Android 10 or later): download `SilenceCut.apk` on your phone and tap it.
Allow "Install unknown apps" for your browser or file manager when asked.

**Command line** (macOS 14 or later, Apple Silicon and Intel):

```sh
curl -fsSL https://github.com/AlirezaBalaei/SilenceCut/releases/latest/download/silencecut-macos.zip -o /tmp/silencecut.zip
unzip -o /tmp/silencecut.zip -d /usr/local/bin    # or any folder on your PATH, e.g. ~/.local/bin
silencecut --version
```

(If you download the zip in a browser instead, macOS may block the binary once: run
`xattr -d com.apple.quarantine /usr/local/bin/silencecut`.)

## Command-line tool

```sh
silencecut remove-silence talk.mp4                      # → "talk (edited).mp4", same format as the input
silencecut remove-silence talk.mp4 -o out.mp4 --threshold -35 --margin 0.25 --min-silence 0.8
silencecut detect talk.mp4 --json                       # preview the cuts, writes nothing
silencecut waveform talk.mp4 --step 1                   # loudness over time (the audio bar)
silencecut cut talk.mp4 --remove 0-12.5 --keep-gaps     # split + delete ranges
silencecut render project.json -o final.mp4             # layers, moved clips, per-layer silence removal
silencecut info talk.mp4                                # the format an export copies
```

Every command has `--help`, `--json` output and clear exit codes. The full manual (all options, the
project JSON format, recipes) is in [docs/CLI.md](docs/CLI.md) and in the tool itself: `silencecut manual`.

**For AI agents:** run `silencecut manual` once, then use `--json --quiet`. Results are on stdout, progress
on stderr. Use `detect` to tune `--threshold` before exporting, and `--dry-run --project-out plan.json` +
`render` for edits beyond silence removal.

## Mac

Build with the Xcode Command Line Tools: `./build.sh` creates `build/SilenceCut.app` and `build/silencecut`.
`./build.sh --install` copies the app to /Applications, `./build.sh --install-cli` copies the command-line tool to /usr/local/bin.

**MKV, WebM and other containers macOS can't play** are first converted to MP4 in a cache folder with
[ffmpeg](https://ffmpeg.org) (`brew install ffmpeg`), then edited like any other file. The original is never touched,
and exports are always .mp4/.mov/.m4v.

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
| Export | ⌘E — same codec, resolution, frame rate, bitrate, rotation, colour and audio format as the first imported video; MKV/WebM sources export as MP4 |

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
