import Foundation

/// The full manual. `silencecut manual` prints it; docs/CLI.md is generated from it.
enum Manual {
    static let text = """
    # silencecut manual

    `silencecut` (version \(cliVersion)) is the command-line tool of [SilenceCut](https://github.com/AlirezaBalaei/SilenceCut).
    It removes the silent parts of videos and makes timeline edits (split, delete, move, layers, close gaps)
    without a user interface. It uses the same engine as the macOS app, so results match it exactly.

    **Exports keep the source's format:** codec (H.264, HEVC incl. 10-bit, ProRes, Motion JPEG), resolution,
    frame rate, bitrate, profile, rotation, colour tags, audio codec (AAC, HE-AAC, ALAC, PCM), sample rate,
    channels, audio bitrate and container (.mp4, .mov, .m4v). The video is re-encoded at the source bitrate
    because of the cuts, so it is not a bit-for-bit copy.

    Requirements: macOS 14 or later. Input: any video macOS can play (MP4, MOV, M4V, …), plus MKV, WebM
    and other containers ffmpeg can read (ffmpeg is used to remux or convert those once into a cached MP4;
    install it with `brew install ffmpeg`). Exports are always .mp4, .mov or .m4v.

    ## Contents

    1. Commands at a glance
    2. Times and ranges
    3. info
    4. detect
    5. waveform
    6. remove-silence
    7. cut
    8. render and the project format
    9. Output, JSON and exit codes
    10. Recipes for agents
    11. How silence detection works
    12. App features and their command-line equivalents

    ## 1. Commands at a glance

    | Command | Writes a video | Purpose |
    |---|---|---|
    | `silencecut info <file>...` | no | Format of a file: what an export copies |
    | `silencecut detect <file>` | no | Silences, planned cuts and kept parts |
    | `silencecut waveform <file>` | no | Loudness over time (the app's audio bar) |
    | `silencecut remove-silence <file>...` | yes | Remove silent parts (optionally also cut ranges) |
    | `silencecut cut <file>...` | yes | Delete or keep time ranges |
    | `silencecut render <project.json>` | yes | Export a multi-layer timeline |
    | `silencecut manual` | no | This manual |
    | `silencecut help [command]` | no | Short help; `<command> --help` works too |
    | `silencecut version` | no | Version |

    Options can come before or after the file names. `--name value` and `--name=value` both work.
    Use `--` before a file name that starts with `-`.

    ## 2. Times and ranges

    - **Time**: `12`, `12.5`, `12.5s`, `500ms`, `1:02`, `1:02.5`, `01:02:03.25` (seconds, mm:ss, hh:mm:ss).
    - **Range**: `START-END`, `START..END`, or `START-end` (until the end). Example: `1:00-1:30`, `90-end`.
    - With several input files, times refer to the inputs placed back to back (the "original timeline").
    - All times are snapped to whole frames of the video.

    ## 3. info

    ```
    silencecut info <file>... [--json]
    ```

    Prints duration, video (codec, upright width/height, stored size, rotation, fps, frame duration, bitrate,
    bit depth, profile, colour primaries/transfer/matrix) and audio (codec, sample rate, channels, bitrate).
    With one file the JSON has a `file` object, with several a `files` array.

    ## 4. detect

    ```
    silencecut detect <file> [--threshold DB] [--min-silence SEC] [--margin SEC]
                             [--margin-before SEC] [--margin-after SEC] [--within RANGE] [--keep-gaps] [--json]
    ```

    Writes nothing. Reports three lists of `{start, end, duration}` (seconds in the file):

    - `silences`: quiet parts at least `--min-silence` long (before margins);
    - `cuts`: what `remove-silence` with the same options removes (each silence minus the margins);
    - `keep`: what it keeps.

    Plus `removedDuration`, `resultDuration`, `cutCount` and the `settings` used.

    ## 5. waveform

    ```
    silencecut waveform <file> [--step SEC] [--from TIME] [--to TIME] [--threshold DB] [--width N] [--json]
    ```

    The loudest RMS level (dBFS, from -100 to 0) in each step (default 0.5 s). Text output draws a bar per row
    (█ above the threshold, ░ silent). JSON: `times` (row start, s), `db`, `silent` (booleans), `step`,
    `thresholdDB`, `from`, `to`. Speech is usually between -30 and -10 dB; room noise between -60 and -40 dB.

    ## 6. remove-silence

    ```
    silencecut remove-silence <file>... [options]
    ```

    | Option | Default | Meaning |
    |---|---|---|
    | `-t`, `--threshold DB` | `-40` | Audio quieter than this is silence. Noisy recording: `-35`/`-30`. Very quiet speaker: `-45`/`-50`. |
    | `--min-silence SEC` | `0.5` | Pauses shorter than this are kept (natural pauses between words). |
    | `--margin SEC` | – | Sets both margins. |
    | `--margin-before SEC` | `0.15` | Silence kept before speech starts (avoids clipping the first syllable). |
    | `--margin-after SEC` | `0.2` | Silence kept after speech ends (lets words ring out). |
    | `--within RANGE` | whole timeline | Only remove silence inside this range. |
    | `--remove RANGE` | – | Also delete this range (repeatable). |
    | `--keep RANGE` | – | Keep only these ranges (repeatable). |
    | `--keep-gaps` | off | Leave removed parts as black, silent gaps instead of joining (output as long as input). |
    | `-o`, `--output FILE` | `<name> (edited).<ext>` | Output path; `.mp4`, `.mov` or `.m4v`. |
    | `-y`, `--overwrite` | off | Replace an existing output. |
    | `--project-out FILE` | – | Also save the result as a project JSON (for `render`). |
    | `--dry-run` | off | Compute everything, write no video (a `--project-out` file is still written). |
    | `--json` | off | JSON result on stdout. |
    | `-q`, `--quiet` | off | No progress on stderr. |

    Order of operations: inputs are joined → `--remove`/`--keep` delete ranges → silence is removed
    (inside `--within`) → gaps are closed (unless `--keep-gaps`). All ranges refer to the original timeline.

    The command line always starts from these factory defaults; it never reads the app's saved settings.

    ## 7. cut

    ```
    silencecut cut <file>... (--remove RANGE | --keep RANGE)... [output options]
    ```

    Splits at the range edges and deletes, like split + delete in the app. The remaining parts are joined
    (ripple delete); `--keep-gaps` leaves black, silent gaps instead. Takes the same output options as
    `remove-silence`. At least one `--remove` or `--keep` is required.

    ## 8. render and the project format

    ```
    silencecut render <project.json> [-o FILE] [-y] [--project-out FILE] [--dry-run] [--json] [-q]
    ```

    A project is JSON. Times are numbers (seconds) or strings (`"1:02.5"`). Unknown keys are ignored.

    ```json
    {
      "version": 1,
      "formatFrom": "talk.mp4",
      "closeGaps": false,
      "layers": [
        {
          "name": "Picture-in-picture",
          "hidden": false,
          "muted": true,
          "clips": [
            { "source": "broll.mov", "in": 5, "out": 9, "at": 12 }
          ]
        },
        {
          "name": "Main",
          "removeSilence": { "threshold": -38, "margin": 0.2 },
          "closeGaps": true,
          "clips": [
            { "source": "talk.mp4", "in": 0, "out": "2:00" },
            { "source": "talk.mp4", "in": "2:30" }
          ]
        }
      ]
    }
    ```

    | Key | Where | Default | Meaning |
    |---|---|---|---|
    | `layers` | top | required | List of layers. **`layers[0]` is the top layer**: its picture covers the layers below. |
    | `formatFrom` | top | first clip's source | File whose format the export copies (must have video). |
    | `closeGaps` | top | `false` | Close gaps on every layer (a layer's own `closeGaps` wins). |
    | `name` | layer | `"Layer N"` | Label only. |
    | `muted` | layer | `false` | Leave this layer's audio out. |
    | `hidden` | layer | `false` | Leave this layer's picture out. |
    | `removeSilence` | layer | off | `true`, or an object with `threshold`, `minSilence`, `margin`, `marginBefore`, `marginAfter`, `closeGaps` (same defaults as the command line). Runs before `closeGaps`. |
    | `closeGaps` | layer | top-level value | Push the layer's clips together starting at 0. |
    | `clips` | layer | `[]` | The layer's clips. |
    | `source` | clip | required | Media file. Relative paths are resolved against the project file's folder; `~` works. |
    | `in` | clip | `0` | Start inside the source. |
    | `out` | clip | end of source | End inside the source (clamped to the source length). |
    | `at` | clip | right after the previous clip of the layer | Position on the timeline. |

    Rules:

    - Clips on one layer must not overlap. Put overlapping clips on separate layers.
    - Where no visible layer has a clip, the picture is black; where no unmuted layer has a clip, the audio is silent.
    - The audio of all unmuted layers is mixed. Pictures of other sizes are scaled to fit (letterboxed).
    - Splitting = two clips with adjacent `in`/`out`. Moving = changing `at`. Deleting = removing the clip.
    - Default output: `<project file name>.<formatFrom extension>` next to the project file.
    - `--project-out` writes the timeline after silence removal and gap closing, with absolute paths and
      every `in`/`out`/`at` filled in. It can be rendered again.

    ## 9. Output, JSON and exit codes

    - Results go to **stdout**; progress and messages go to **stderr** (one line per 10 % when stderr is not a
      terminal). `--quiet` silences stderr except errors and warnings.
    - With `--json`, stdout holds exactly one JSON object. On success it has `"ok": true`; on failure
      `{"ok": false, "error": "...", "errorKind": "usage|input|failed", "exitCode": N}`.
    - Success JSON of `remove-silence`, `cut` and `render` includes: `output`, `originalDuration` (or
      `timelineDuration`), `outputDuration`, `removedDuration`, `removedBySilence`, `removedByRanges`,
      `silenceCuts`, `segments` (`[{layer, source, in, out, at}]`), `format` (summary of the copied format),
      `settings`, `dryRun`, `elapsedSeconds`.
    - The video is written to a hidden temporary file in the output folder and moved into place when finished,
      so a failed or interrupted export never leaves a half-written output. Ctrl-C cancels cleanly.
    - The output may never be one of the inputs. An existing output is only replaced with `--overwrite`.

    | Exit code | Meaning |
    |---|---|
    | 0 | Success |
    | 1 | Export failed (encoder or disk error) |
    | 2 | Bad command line (unknown option, bad time, output exists, …) |
    | 3 | Input problem (file missing or unreadable, no audio for silence detection, invalid project) |
    | 130 | Interrupted (Ctrl-C) |

    ## 10. Recipes for agents

    Remove silence with the defaults and get machine-readable results:

    ```sh
    silencecut remove-silence "$IN" -o "$OUT" --json --quiet
    ```

    Tune before exporting (fast: only reads the audio):

    ```sh
    silencecut detect "$IN" --json | jq '{resultDuration, cutCount}'
    silencecut detect "$IN" --threshold -35 --json | jq '{resultDuration, cutCount}'
    ```

    If `cutCount` is 0 or tiny, the threshold is too low for the recording's noise floor; check `waveform`
    and raise `--threshold` to a few dB above the noise level. If speech gets cut, lower `--threshold` or raise
    the margins. If the result feels choppy, raise `--min-silence` (0.8–1.0) or the margins (0.25–0.3).

    Trim the start and end, then remove silence:

    ```sh
    silencecut remove-silence "$IN" --keep 0:04-14:31 -o "$OUT"
    ```

    Edit by hand-off: save the plan as a project, change it, render it:

    ```sh
    silencecut remove-silence "$IN" --dry-run --project-out plan.json
    # edit plan.json (drop clips, move them, add layers)
    silencecut render plan.json -o "$OUT"
    ```

    Join several recordings and remove silence across all of them:

    ```sh
    silencecut remove-silence part1.mov part2.mov part3.mov -o full.mov
    ```

    Only check whether a file can be processed:

    ```sh
    silencecut info "$IN" --json | jq '.file | {video: (.video != null), audio: (.audio != null)}'
    ```

    ## 11. How silence detection works

    1. The audio is mixed to mono and measured in 10 ms windows (RMS level).
    2. Windows at or above `--threshold` are "loud"; runs of loud windows are speech.
    3. Quiet stretches shorter than `--min-silence` between speech are kept (also at the very start and end).
    4. Each speech part is widened by `--margin-before` and `--margin-after`, snapped outward to whole frames,
       and parts that now touch are merged.
    5. Everything outside the widened parts is removed; with gap closing (the default) the rest is joined.

    So each remaining pause is at most `margin-after + margin-before` long (0.35 s by default), unless it was
    shorter than `--min-silence` to begin with.

    ## 12. App features and their command-line equivalents

    | In the app | On the command line |
    |---|---|
    | Import a video | the input file(s) |
    | Right-click → Remove Silent Parts | `remove-silence` (whole timeline) or `--within RANGE`; per layer: `"removeSilence"` in a project |
    | Settings: threshold, minimum silence, margins, close gaps | `--threshold`, `--min-silence`, `--margin-before`, `--margin-after`, `--keep-gaps` |
    | Audio bar under each clip | `waveform` |
    | Split (S) | adjacent clips in a project; `cut` splits at range edges automatically |
    | Delete (⌫) / Ripple delete (⇧⌫) | `cut --remove RANGE --keep-gaps` / `cut --remove RANGE` |
    | Move a clip / another layer | `"at"` and `layers` in a project |
    | Close Gap / Close All Gaps (G) | `"closeGaps": true` on a layer; the default for `cut` and `remove-silence` |
    | Mute / hide a layer | `"muted"` / `"hidden"` |
    | Export (⌘E) | every writing command; the format always follows the source |
    """
}
