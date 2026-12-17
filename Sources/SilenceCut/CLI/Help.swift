import Foundation

enum Help {
    static let overview = """
    silencecut \(cliVersion) — remove the silent parts of videos and edit them from the command line.
    Same engine as the SilenceCut app: exports keep the source's codec, resolution, frame rate,
    bitrate, rotation, colour, audio format and container.

    USAGE
      silencecut <command> [arguments] [options]

    COMMANDS
      info <file>...              Show a file's format (what an export will copy)
      detect <file>               List silences and what remove-silence would cut (writes nothing)
      waveform <file>             Loudness over time, like the audio bar under each clip
      remove-silence <file>...    Remove the silent parts and export
      cut <file>...               Remove (--remove) or keep (--keep) time ranges and export
      render <project.json>       Export a multi-layer timeline described in JSON
      manual                      Print the full manual (Markdown): every option, the project format, recipes
      help [command]              Show help for a command
      version                     Print the version

    COMMON OPTIONS
      --json        Print one JSON object on stdout (also for errors: {"ok": false, ...})
      -q, --quiet   No progress or messages on stderr
      -h, --help    Help for the command

    QUICK START
      silencecut remove-silence talk.mp4                         # → "talk (edited).mp4"
      silencecut remove-silence talk.mp4 -o out.mp4 --threshold -35 --margin 0.25
      silencecut detect talk.mp4 --json                          # preview the cuts first
      silencecut cut talk.mp4 --remove 0-12.5 --remove 5:40-end -o trimmed.mp4

    EXIT CODES
      0 success · 1 export failed · 2 bad command line · 3 unreadable input or invalid project · 130 interrupted

    For AI agents: run `silencecut manual` once; it documents everything in one page.
    """

    static func command(_ name: String) -> String? {
        switch name {
        case "info": return info
        case "detect": return detect
        case "waveform": return waveform
        case "remove-silence": return removeSilence
        case "cut": return cut
        case "render": return render
        case "manual": return "silencecut manual\n\nPrints the complete manual as Markdown (options, project format, recipes, exit codes)."
        case "help": return overview
        case "version": return "silencecut version\n\nPrints the version (also: silencecut --version)."
        default: return nil
        }
    }

    static let silenceOptions = """
      -t, --threshold DB      Audio quieter than this counts as silence. Default -40 (dB, 0 = full scale).
                              Raise it (e.g. -30) for noisy recordings, lower it (e.g. -50) for quiet ones.
      --min-silence SEC       Pauses shorter than this are kept. Default 0.5
      --margin SEC            Silence kept on both sides of speech (sets the two options below)
      --margin-before SEC     Silence kept before speech starts. Default 0.15
      --margin-after SEC      Silence kept after speech ends. Default 0.2
      --within RANGE          Only remove silence inside this part of the timeline, e.g. 1:00-5:00
    """

    static let outputOptions = """
      -o, --output FILE       Output path (.mp4, .mov or .m4v). Default: "<input name> (edited).<input ext>"
                              next to the first input
      -y, --overwrite         Replace the output if it exists (otherwise that is an error)
      --keep-gaps             Leave removed parts as black/silent gaps (same length as the input)
                              instead of joining what remains
      --project-out FILE      Also save the edit as a project JSON (edit it, then `silencecut render`)
      --dry-run               Do everything except writing the video; print the plan
      --json                  Print the result as JSON on stdout
      -q, --quiet             No progress on stderr
    """

    static let times = """
    TIMES AND RANGES
      Times: 12 · 12.5 · 12.5s · 500ms · 1:02 · 1:02.5 · 01:02:03.25
      Ranges: START-END · START..END · START-end (to the end of the timeline)
      With several inputs, times refer to the inputs placed back to back.
    """

    static let info = """
    silencecut info <file>... [--json]

    Shows each file's duration, video (codec, size, frame rate, bitrate, bit depth, rotation, colour)
    and audio (codec, sample rate, channels, bitrate). This is exactly what an export copies.

    EXAMPLES
      silencecut info talk.mp4
      silencecut info a.mov b.mov --json
    """

    static let detect = """
    silencecut detect <file> [options]

    Finds the silences without writing anything. Lists:
      silences  quiet parts at least --min-silence long
      cuts      what remove-silence would remove (each silence minus the margins)
      keep      what remove-silence would keep
    Use it to tune --threshold and the margins before exporting.

    OPTIONS
    \(silenceOptions)
      --keep-gaps             Report the result length as if gaps were kept
      --json                  JSON: {silences, cuts, keep: [{start, end, duration}], removedDuration, resultDuration, ...}

    \(times)

    EXAMPLES
      silencecut detect talk.mp4
      silencecut detect talk.mp4 --threshold -35 --min-silence 0.8 --json
    """

    static let waveform = """
    silencecut waveform <file> [options]

    Prints the loudness (peak RMS, dB) for every step of the audio, marked silent when below the
    threshold: the same information as the audio bar under each clip in the app.

    OPTIONS
      --step SEC        Length of each row. Default 0.5
      --from TIME       Start. Default 0
      --to TIME         End. Default: the end of the file
      -t, --threshold DB  Level that counts as silent in the output. Default -40
      --width N         Width of the text bars (10-200). Default 50
      --json            JSON: {times: [...], db: [...], silent: [...], step, thresholdDB}

    EXAMPLES
      silencecut waveform talk.mp4 --step 1
      silencecut waveform talk.mp4 --from 2:00 --to 2:30 --step 0.1 --json
    """

    static let removeSilence = """
    silencecut remove-silence <file>... [options]

    Removes the silent parts and exports, keeping a margin of silence around speech so words are
    not clipped. Several inputs are joined in order first (the export copies the first one's format).
    --remove/--keep ranges (see `silencecut help cut`) can be combined with silence removal.

    SILENCE OPTIONS
    \(silenceOptions)

    EDIT OPTIONS
      --remove RANGE    Also delete this range (repeatable)
      --keep RANGE      Keep only these ranges (repeatable)

    OUTPUT OPTIONS
    \(outputOptions)

    \(times)

    EXAMPLES
      silencecut remove-silence talk.mp4
      silencecut remove-silence talk.mp4 -o talk-tight.mp4 --margin 0.1 --min-silence 0.3
      silencecut remove-silence noisy.mov -t -30 --overwrite -o clean.mov
      silencecut remove-silence part1.mp4 part2.mp4 -o joined.mp4
      silencecut remove-silence talk.mp4 --remove 0-8 --within 8-end --json
      silencecut remove-silence talk.mp4 --dry-run --project-out talk.json   # edit, then render
    """

    static let cut = """
    silencecut cut <file>... (--remove RANGE | --keep RANGE)... [options]

    Splits the video at the range edges and deletes parts, like split + delete in the app.
    What remains is joined (ripple delete) unless --keep-gaps is given.

    EDIT OPTIONS
      --remove RANGE    Delete this range. Repeatable
      --keep RANGE      Keep only these ranges, delete everything else. Repeatable
      (Both may be combined; all ranges refer to the original timeline.)

    OUTPUT OPTIONS
    \(outputOptions)

    \(times)

    EXAMPLES
      silencecut cut talk.mp4 --remove 0-12.5 -o no-intro.mp4
      silencecut cut talk.mp4 --keep 1:00-2:30 --keep 4:00-4:45 -o highlights.mp4
      silencecut cut talk.mp4 --remove 30-40 --keep-gaps -o with-gap.mp4
    """

    static let render = """
    silencecut render <project.json> [options]

    Exports a timeline described in JSON: several layers, clips placed anywhere (moved), split
    pieces, muted/hidden layers, silence removal and gap closing per layer. This covers everything
    the app's timeline can do. Get a starting file with `--project-out` from remove-silence or cut.

    PROJECT FORMAT (times: seconds or strings like "1:02.5")
      {
        "formatFrom": "talk.mp4",          // optional: whose format to copy (default: first clip's source)
        "closeGaps": false,                // optional: close gaps on every layer
        "layers": [                        // layers[0] is the TOP layer (covers the ones below)
          {
            "name": "Overlay",             // optional
            "muted": false, "hidden": false,   // optional: drop this layer's audio / video
            "removeSilence": true,         // optional: true or {"threshold": -35, "minSilence": 0.5,
                                           //   "margin": 0.2, "marginBefore": 0.15, "marginAfter": 0.2,
                                           //   "closeGaps": true}
            "closeGaps": true,             // optional: push this layer's clips together from 0
            "clips": [
              {"source": "talk.mp4", "in": 0, "out": 12.5, "at": 0},
              {"source": "talk.mp4", "in": "1:00", "out": "1:30"}   // "at" omitted: right after the previous clip
            ]
          }
        ]
      }
      Relative paths are resolved against the project file's folder. "in" defaults to 0, "out" to
      the end of the source. Clips on one layer must not overlap; use another layer instead.
      Where no layer has a clip, the video is black and silent. The audio of every unmuted layer is mixed.

    OPTIONS
      -o, --output FILE       Output path. Default: "<project name>.<format source ext>" next to the project
      -y, --overwrite         Replace the output if it exists
      --project-out FILE      Save the timeline after silence removal / gap closing (absolute paths)
      --dry-run               Validate and print the plan without writing
      --json                  Print the result as JSON
      -q, --quiet             No progress on stderr

    EXAMPLES
      silencecut render edit.json -o final.mp4
      silencecut render edit.json --dry-run --json
    """
}
