import AVFoundation
import Foundation

/// `silencecut` — the command-line face of SilenceCut. Same engine as the app.
enum CLI {
    static let commands = ["info", "detect", "waveform", "remove-silence", "cut", "render", "manual", "help", "version"]

    /// True when the process was started as a command-line tool rather than as the app.
    static func shouldHandle(_ args: [String]) -> Bool {
        let name = URL(fileURLWithPath: args[0]).lastPathComponent
        if name == "silencecut" { return true }
        guard args.count > 1 else { return false }
        return commands.contains(args[1]) || ["--help", "-h", "--version", "-V"].contains(args[1])
    }

    static func start(_ args: [String]) -> Never {
        signal(SIGINT, SIG_IGN)
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler {
            Interrupt.shared.fire()
            FileHandle.standardError.write("\ninterrupted\n".data(using: .utf8)!)
            exit(130)
        }
        sigint.resume()
        Task {
            let code = await run(Array(args.dropFirst()))
            exit(code)
        }
        dispatchMain()
    }

    static func run(_ args: [String]) async -> Int32 {
        guard let cmd = args.first else {
            print(Help.overview)
            return 0
        }
        let rest = Array(args.dropFirst())
        let wantsJSON = rest.contains("--json")
        do {
            if rest.contains("--help") || rest.contains("-h") {
                guard let h = Help.command(cmd) else { throw CLIError.usage("Unknown command '\(cmd)'. Run: silencecut help") }
                print(h)
                return 0
            }
            switch cmd {
            case "help":
                if let topic = rest.first {
                    guard let h = Help.command(topic) else { throw CLIError.usage("No help for '\(topic)'. Commands: \(commands.joined(separator: ", "))") }
                    print(h)
                } else {
                    print(Help.overview)
                }
            case "--help", "-h": print(Help.overview)
            case "version", "--version", "-V": print("silencecut \(cliVersion)")
            case "manual": print(Manual.text)
            case "info": try await Commands.info(rest)
            case "detect": try await Commands.detect(rest)
            case "waveform": try await Commands.waveform(rest)
            case "remove-silence": try await Commands.edit(rest, command: "remove-silence")
            case "cut": try await Commands.edit(rest, command: "cut")
            case "render": try await Commands.render(rest)
            default:
                throw CLIError.usage("Unknown command '\(cmd)'. Commands: \(commands.joined(separator: ", ")). Run: silencecut help")
            }
            return 0
        } catch let e as CLIError {
            report(e, json: wantsJSON)
            return e.exitCode
        } catch is CancellationError {
            report(.failed("Cancelled."), json: wantsJSON)
            return 1
        } catch {
            report(.failed(error.localizedDescription), json: wantsJSON)
            return 1
        }
    }

    private static func report(_ e: CLIError, json: Bool) {
        if json {
            print(Console.jsonString(["ok": false, "error": e.message, "errorKind": e.kind, "exitCode": Int(e.exitCode)]))
        }
        FileHandle.standardError.write("error: \(e.message)\n".data(using: .utf8)!)
    }
}

/// Lets Ctrl-C cancel an export and remove its partial file.
final class Interrupt: @unchecked Sendable {
    static let shared = Interrupt()
    private let lock = NSLock()
    private var handlers: [() -> Void] = []
    func add(_ h: @escaping () -> Void) { lock.withLock { handlers.append(h) } }
    func fire() { lock.withLock { handlers }.forEach { $0() } }
}

enum Commands {
    // MARK: Shared option sets

    static let silenceValued: Set<String> = ["--threshold", "--min-silence", "--margin", "--margin-before", "--margin-after", "--within"]
    static let outputValued: Set<String> = ["--output", "--project-out"]
    static let common: Set<String> = ["--json", "--quiet"]
    static let aliases = ["-o": "--output", "-q": "--quiet", "-y": "--overwrite", "-t": "--threshold"]

    static func silenceSettings(_ a: ParsedArgs) throws -> SilenceSettings {
        var s = SilenceSettings.cliDefaults
        if let v = try a.number("--threshold", in: -100...0) { s.thresholdDB = v }
        if let v = try a.time("--min-silence") { s.minSilence = v }
        if let v = try a.time("--margin") { s.marginBefore = v; s.marginAfter = v }
        if let v = try a.time("--margin-before") { s.marginBefore = v }
        if let v = try a.time("--margin-after") { s.marginAfter = v }
        s.closeGaps = !a.has("--keep-gaps")
        return s
    }

    static func settingsJSON(_ s: SilenceSettings) -> [String: Any] {
        ["thresholdDB": round3(s.thresholdDB), "minSilence": round3(s.minSilence), "marginBefore": round3(s.marginBefore),
         "marginAfter": round3(s.marginAfter), "closeGaps": s.closeGaps]
    }

    static func settingsText(_ s: SilenceSettings) -> String {
        String(format: "threshold %.0f dB, min silence %.2f s, margins %.2f s before / %.2f s after speech%@",
               s.thresholdDB, s.minSilence, s.marginBefore, s.marginAfter, s.closeGaps ? "" : ", gaps kept")
    }

    static func range(_ a: ParsedArgs, _ name: String, total: Double) throws -> (Double, Double)? {
        guard let s = a.last(name) else { return nil }
        return try parseRange(s, name: name, total: total)
    }

    static func parseRange(_ s: String, name: String, total: Double) throws -> (Double, Double) {
        guard let r = CLITime.parseRange(s) else {
            throw CLIError.usage("\(name): '\(s)' is not a range. Use START-END, e.g. 0:05-0:12.5, 90-end or 1:00..1:30.")
        }
        return (min(r.0, total), min(r.1 ?? total, total))
    }

    // MARK: Loading

    static func load(_ paths: [String], console: Console) async throws -> [MediaItem] {
        var items: [MediaItem] = []
        for p in paths {
            let url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError.input("File not found: \(p)") }
            do {
                items.append(try await MediaItem.load(url: url) { console.info($0) })
            } catch {
                throw CLIError.input("Could not open \(p): \(error.localizedDescription)")
            }
        }
        return items
    }

    static func analyze(_ items: [MediaItem], console: Console) throws {
        for m in items where !m.audioAnalyzed {
            guard let a = m.audio else { m.audioAnalyzed = true; continue }
            console.info("Analyzing audio of \(m.name)…")
            do {
                m.envelope = try MediaAnalyzer.envelope(asset: m.asset, track: a.track, rate: m.envelopeRate)
            } catch {
                throw CLIError.input("Could not read the audio of \(m.name): \(error.localizedDescription)")
            }
            m.audioAnalyzed = true
        }
    }

    static func frame(_ m: MediaItem) -> Double { m.video?.frameDuration.seconds ?? 1.0 / 30 }

    // MARK: info

    static func info(_ args: [String]) async throws {
        let a = try ParsedArgs(args, spec: .init(valued: [], boolean: common, aliases: aliases), command: "info")
        guard !a.positional.isEmpty else { throw CLIError.usage("Usage: silencecut info <file>... [--json]") }
        let console = Console(quiet: true, json: a.has("--json"))
        let items = try await load(a.positional, console: console)
        let text = items.map { m in
            var lines = ["\(m.originalURL.path)", "  duration  \(CLITime.format(m.duration)) (\(String(format: "%.3f", m.duration)) s)"]
            if let v = m.video {
                lines.append("  video     \(v.summary)\(rotation(v) != 0 ? " · rotated \(rotation(v))°" : "")")
            } else {
                lines.append("  video     none (SilenceCut can analyze this file but only exports files with video)")
            }
            lines.append("  audio     \(m.audio?.summary ?? "none (nothing to detect silence in)")")
            lines.append("  container \(m.sourceExtension.uppercased())")
            if m.isConverted {
                lines.append("  converted \(m.url.path) (cached MP4 that SilenceCut edits)")
            }
            lines.append("  export    \(m.formatSummary)")
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
        let files = items.map(describe)
        console.result(text: text, json: items.count == 1 ? ["file": files[0]] : ["files": files])
    }

    static func rotation(_ v: VideoInfo) -> Int {
        let deg = Int((atan2(v.transform.b, v.transform.a) * 180 / .pi).rounded())
        return (deg + 360) % 360
    }

    static func describe(_ m: MediaItem) -> [String: Any] {
        var d: [String: Any] = [
            "path": m.originalURL.path, "name": m.name, "container": m.sourceExtension,
            "duration": round3(m.duration), "exportSummary": m.formatSummary,
            "exportContainer": m.fileExtension,
        ]
        if m.isConverted { d["convertedPath"] = m.url.path }
        if let v = m.video {
            let up = v.uprightSize
            var vd: [String: Any] = [
                "codec": v.codecName, "width": Int(up.width), "height": Int(up.height),
                "storedWidth": Int(v.naturalSize.width), "storedHeight": Int(v.naturalSize.height),
                "rotation": rotation(v), "fps": round3(v.fps),
                "frameDuration": "\(v.frameDuration.value)/\(v.frameDuration.timescale)",
                "bitrate": Int(v.bitrate), "bitDepth": v.bitsPerComponent,
            ]
            if let p = v.profileLevel { vd["profile"] = p }
            if let c = v.colorPrimaries { vd["colorPrimaries"] = c }
            if let t = v.transferFunction { vd["transferFunction"] = t }
            if let y = v.yCbCrMatrix { vd["yCbCrMatrix"] = y }
            d["video"] = vd
        } else {
            d["video"] = NSNull()
        }
        if let au = m.audio {
            d["audio"] = ["codec": audioCodec(au), "sampleRate": Int(au.sampleRate), "channels": au.channels,
                          "bitrate": Int(au.bitrate), "summary": au.summary] as [String: Any]
        } else {
            d["audio"] = NSNull()
        }
        return d
    }

    static func audioCodec(_ a: AudioInfo) -> String {
        switch a.formatID {
        case kAudioFormatLinearPCM: return "PCM"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "HE-AAC"
        case kAudioFormatMPEG4AAC: return "AAC"
        default: return a.formatID.fourCCString.trimmingCharacters(in: .whitespaces)
        }
    }

    // MARK: detect

    static func detect(_ args: [String]) async throws {
        let a = try ParsedArgs(args, spec: .init(valued: silenceValued, boolean: common, aliases: aliases), command: "detect")
        guard a.positional.count == 1 else { throw CLIError.usage("Usage: silencecut detect <file> [options]. See: silencecut help detect") }
        let console = Console(quiet: a.has("--quiet") || a.has("--json"), json: a.has("--json"))
        let m = try await load(a.positional, console: console)[0]
        guard m.audio != nil else { throw CLIError.input("\(m.name) has no audio track, so there is no silence to detect.") }
        let settings = try silenceSettings(a)
        let (s, e) = try range(a, "--within", total: m.duration) ?? (0, m.duration)
        try analyze([m], console: console)
        let f = frame(m)

        var raw = settings
        raw.marginBefore = 0
        raw.marginAfter = 0
        let loud = SilenceDetector.keepRanges(envelope: m.envelope, rate: m.envelopeRate, from: s, to: e, settings: raw, frame: f)
        let keep = SilenceDetector.keepRanges(envelope: m.envelope, rate: m.envelopeRate, from: s, to: e, settings: settings, frame: f)
        let silences = gaps(in: (s, e), keeping: loud)
        let cuts = gaps(in: (s, e), keeping: keep)
        let removed = cuts.reduce(0) { $0 + $1.1 - $1.0 }

        func rows(_ rs: [(Double, Double)]) -> [[String: Any]] {
            rs.map { ["start": round3($0.0), "end": round3($0.1), "duration": round3($0.1 - $0.0)] }
        }
        func lines(_ rs: [(Double, Double)]) -> String {
            rs.isEmpty ? "  (none)" : rs.map { "  \(CLITime.format($0.0)) – \(CLITime.format($0.1))  (\(String(format: "%.2f", $0.1 - $0.0)) s)" }.joined(separator: "\n")
        }
        let resultDuration = settings.closeGaps ? m.duration - removed : m.duration
        let text = """
        \(m.name): \(settingsText(settings))\(s > 0 || e < m.duration ? "\nOnly within \(CLITime.format(s)) – \(CLITime.format(e))" : "")

        Silences (\(silences.count)):
        \(lines(silences))

        Will be cut (silences minus the margins) (\(cuts.count)):
        \(lines(cuts))

        Will be kept (\(keep.count)):
        \(lines(keep))

        \(String(format: "%.2f s → %.2f s (removes %.2f s in %d cuts)", m.duration, resultDuration, removed, cuts.count))
        """
        console.result(text: text, json: [
            "file": m.originalURL.path, "duration": round3(m.duration), "within": ["start": round3(s), "end": round3(e)],
            "settings": settingsJSON(settings), "silences": rows(silences), "cuts": rows(cuts), "keep": rows(keep),
            "removedDuration": round3(removed), "resultDuration": round3(resultDuration), "cutCount": cuts.count,
        ])
    }

    static func gaps(in span: (Double, Double), keeping keep: [(Double, Double)]) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        var t = span.0
        for k in keep {
            if k.0 - t > 1e-4 { out.append((t, k.0)) }
            t = max(t, k.1)
        }
        if span.1 - t > 1e-4 { out.append((t, span.1)) }
        return out
    }

    // MARK: waveform

    static func waveform(_ args: [String]) async throws {
        let a = try ParsedArgs(args, spec: .init(valued: ["--step", "--from", "--to", "--threshold", "--width"], boolean: common, aliases: aliases), command: "waveform")
        guard a.positional.count == 1 else { throw CLIError.usage("Usage: silencecut waveform <file> [--step SEC] [--from T] [--to T] [--json]") }
        let console = Console(quiet: a.has("--quiet") || a.has("--json"), json: a.has("--json"))
        let m = try await load(a.positional, console: console)[0]
        guard m.audio != nil else { throw CLIError.input("\(m.name) has no audio track.") }
        let step = try a.time("--step") ?? 0.5
        guard step >= 0.01 else { throw CLIError.usage("--step must be at least 0.01 s.") }
        let from = min(try a.time("--from") ?? 0, m.duration)
        let to = min(try a.time("--to") ?? m.duration, m.duration)
        guard to > from else { throw CLIError.usage("--to must be after --from.") }
        let threshold = try a.number("--threshold", in: -100...0) ?? SilenceSettings.cliDefaults.thresholdDB
        let width = Int(try a.number("--width", in: 10...200) ?? 50)
        try analyze([m], console: console)

        var times: [NSDecimalNumber] = []
        var levels: [Double] = []
        var t = from
        while t < to - 1e-9 {
            let peak = Double(m.peak(from: t, to: min(to, t + step)))
            times.append(round3(t))
            levels.append((max(-100, 20 * log10(max(peak, 1e-5))) * 10).rounded() / 10)
            t += step
        }
        let floor = -60.0
        let text = zip(times, levels).map { t0, db in
            let t = t0.doubleValue
            let n = Int(((max(floor, db) - floor) / -floor * Double(width)).rounded())
            let bar = String(repeating: db >= threshold ? "█" : "░", count: max(n, db > floor ? 1 : 0))
            return "\(CLITime.format(t))  \(String(format: "%6.1f", db)) dB  \(bar)\(db < threshold ? "  silent" : "")"
        }.joined(separator: "\n")
        console.result(text: "\(m.name): peak loudness per \(step) s (█ = louder than \(Int(threshold)) dB, ░ = silent)\n" + text, json: [
            "file": m.originalURL.path, "step": round3(step), "from": round3(from), "to": round3(to), "thresholdDB": round3(threshold),
            "times": times, "db": levels.map { NSDecimalNumber(string: String(format: "%.1f", $0)) }, "silent": levels.map { $0 < threshold },
        ])
    }

    // MARK: remove-silence / cut

    static func edit(_ args: [String], command: String) async throws {
        let isSilence = command == "remove-silence"
        var valued = outputValued.union(["--remove", "--keep"])
        if isSilence { valued.formUnion(silenceValued) }
        let a = try ParsedArgs(args, spec: .init(valued: valued, boolean: common.union(["--keep-gaps", "--dry-run", "--overwrite"]), aliases: aliases), command: command)
        guard !a.positional.isEmpty else { throw CLIError.usage("Usage: silencecut \(command) <file>... [options]. See: silencecut help \(command)") }
        if !isSilence, a.all("--remove").isEmpty, a.all("--keep").isEmpty {
            throw CLIError.usage("cut needs at least one --remove RANGE or --keep RANGE. See: silencecut help cut")
        }
        let console = Console(quiet: a.has("--quiet"), json: a.has("--json"))
        let started = Date()
        let items = try await load(a.positional, console: console)
        let format = items[0]
        let f = frame(format)
        var settings = isSilence ? try silenceSettings(a) : SilenceSettings.cliDefaults
        settings.closeGaps = !a.has("--keep-gaps")

        var layers = TimelineOps.sequence(items)
        let total = TimelineOps.duration(layers)

        // Every time on the command line refers to the original timeline (the inputs back to back),
        // so cut first without moving anything, then remove silence in place, then close the gaps.
        var removedRanges = try a.all("--remove").map { try parseRange($0, name: "--remove", total: total) }
        let keeps = try a.all("--keep").map { try parseRange($0, name: "--keep", total: total) }
        if !keeps.isEmpty { removedRanges += TimelineOps.complement(keeps, total: total) }
        let within = isSilence ? try range(a, "--within", total: total) : nil
        let output = try outputURL(a.last("--output"), defaultFor: format, sources: items, overwrite: a.has("--overwrite"), dryRun: a.has("--dry-run"))
        layers = TimelineOps.removeRanges(layers, removedRanges, closeGaps: false, frame: f)
        let cutByRanges = TimelineOps.normalize(removedRanges).reduce(0) { $0 + $1.1 - $1.0 }

        var silenceCuts = 0
        var silenceRemoved = 0.0
        if isSilence {
            if items.allSatisfy({ $0.audio == nil }) { throw CLIError.input("The input has no audio track, so there is no silence to remove.") }
            try analyze(items, console: console)
            var inPlace = settings
            inPlace.closeGaps = false
            let r = TimelineOps.removeSilence(layers, media: mediaMap(items), settings: inPlace, frame: f, within: within)
            layers = r.layers
            silenceCuts = r.cuts
            silenceRemoved = r.removed
        }
        if settings.closeGaps { layers = layers.map(TimelineOps.closeAllGaps) }
        guard !layers.flatMap(\.clips).isEmpty else { throw CLIError.input("Nothing is left to export: every part was removed.") }

        let media = mediaMap(items)
        if let p = a.last("--project-out") {
            let url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
            try ProjectIO.save(layers: layers, media: media, format: format, to: url)
            console.info("Saved project to \(url.path)")
        }

        let outDuration = TimelineOps.duration(layers)
        var summary: [String: Any] = [
            "command": command, "inputs": items.map { $0.originalURL.path }, "originalDuration": round3(total),
            "outputDuration": round3(outDuration), "removedDuration": round3(total - outDuration),
            "removedBySilence": round3(silenceRemoved), "removedByRanges": round3(cutByRanges),
            "silenceCuts": silenceCuts, "segments": segments(layers, media), "format": format.formatSummary,
            "dryRun": a.has("--dry-run"),
        ]
        if isSilence { summary["settings"] = settingsJSON(settings) }
        if let p = a.last("--project-out") { summary["project"] = URL(fileURLWithPath: (p as NSString).expandingTildeInPath).path }
        var text = String(format: "%.2f s → %.2f s", total, outDuration)
        if isSilence { text += String(format: " (%d silent parts, %.2f s; %@)", silenceCuts, silenceRemoved, settingsText(settings)) }
        if cutByRanges > 0 { text += String(format: "; %.2f s removed by ranges", cutByRanges) }

        if a.has("--dry-run") {
            summary["output"] = output.path
            console.result(text: "Dry run, nothing written. \(text)\nWould write: \(output.path)", json: summary)
            return
        }
        try await export(layers: layers, media: media, format: format, to: output, console: console)
        summary["output"] = output.path
        summary["elapsedSeconds"] = round3(Date().timeIntervalSince(started))
        console.result(text: "Wrote \(output.path)\n\(text)\nFormat: \(format.formatSummary)", json: summary)
    }

    static func mediaMap(_ items: [MediaItem]) -> [UUID: MediaItem] {
        Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    }

    static func segments(_ layers: [Layer], _ media: [UUID: MediaItem]) -> [[String: Any]] {
        layers.enumerated().flatMap { li, l in
            l.clips.sorted { $0.start < $1.start }.map { c -> [String: Any] in
                ["layer": li, "source": media[c.mediaID]?.originalURL.path ?? "", "in": round3(c.sourceStart),
                 "out": round3(c.sourceEnd), "at": round3(c.start)]
            }
        }
    }

    // MARK: render

    static func render(_ args: [String]) async throws {
        let a = try ParsedArgs(args, spec: .init(valued: outputValued, boolean: common.union(["--dry-run", "--overwrite"]), aliases: aliases), command: "render")
        guard a.positional.count == 1 else { throw CLIError.usage("Usage: silencecut render <project.json> [-o OUT] [options]. See: silencecut help render") }
        let console = Console(quiet: a.has("--quiet"), json: a.has("--json"))
        let started = Date()
        let projectURL = URL(fileURLWithPath: (a.positional[0] as NSString).expandingTildeInPath).standardizedFileURL
        let data: Data
        do { data = try Data(contentsOf: projectURL) } catch { throw CLIError.input("Could not read \(projectURL.path).") }
        let project: ProjectFile
        do {
            project = try JSONDecoder().decode(ProjectFile.self, from: data)
        } catch let DecodingError.keyNotFound(key, ctx) {
            throw CLIError.input("Project: missing \"\(key.stringValue)\" at \(path(ctx)). See: silencecut help render")
        } catch DecodingError.dataCorrupted(let ctx) where ctx.codingPath.isEmpty {
            throw CLIError.input("\(projectURL.lastPathComponent) is not valid JSON. See the format: silencecut help render")
        } catch let DecodingError.typeMismatch(_, ctx), let DecodingError.dataCorrupted(ctx) {
            throw CLIError.input("Project: \(ctx.debugDescription) at \(path(ctx)).")
        } catch {
            throw CLIError.input("Project is not valid JSON: \(error.localizedDescription)")
        }
        var loaded = try await ProjectIO.load(project, baseDir: projectURL.deletingLastPathComponent())
        let f = frame(loaded.format)
        let total = TimelineOps.duration(loaded.layers)

        var silenceCuts = 0
        var silenceRemoved = 0.0
        if !loaded.silenceLayers.isEmpty {
            let ids = Set(loaded.silenceLayers.flatMap { loaded.layers[$0.0].clips.map(\.mediaID) })
            try analyze(ids.compactMap { loaded.media[$0] }, console: console)
            for (li, s) in loaded.silenceLayers {
                let r = TimelineOps.removeSilence(loaded.layers, media: loaded.media, settings: s, frame: f, onlyLayers: [li])
                loaded.layers = r.layers
                silenceCuts += r.cuts
                silenceRemoved += r.removed
            }
        }
        for li in loaded.closeGapsLayers { loaded.layers[li] = TimelineOps.closeAllGaps(loaded.layers[li]) }
        guard !loaded.layers.flatMap(\.clips).isEmpty else { throw CLIError.input("The project has no clips to render.") }

        let defaultName = projectURL.deletingPathExtension().lastPathComponent + "." + loaded.format.fileExtension
        let output = try outputURL(a.last("--output") ?? projectURL.deletingLastPathComponent().appendingPathComponent(defaultName).path,
                                   defaultFor: loaded.format, sources: Array(loaded.media.values),
                                   overwrite: a.has("--overwrite"), dryRun: a.has("--dry-run"))
        if let p = a.last("--project-out") {
            try ProjectIO.save(layers: loaded.layers, media: loaded.media, format: loaded.format,
                               to: URL(fileURLWithPath: (p as NSString).expandingTildeInPath))
        }
        let outDuration = TimelineOps.duration(loaded.layers)
        var summary: [String: Any] = [
            "command": "render", "project": projectURL.path, "layers": loaded.layers.count,
            "timelineDuration": round3(total), "outputDuration": round3(outDuration),
            "silenceCuts": silenceCuts, "removedBySilence": round3(silenceRemoved),
            "segments": segments(loaded.layers, loaded.media), "format": loaded.format.formatSummary,
            "formatFrom": loaded.format.originalURL.path, "dryRun": a.has("--dry-run"), "output": output.path,
        ]
        let text = String(format: "%d layer(s), %.2f s%@", loaded.layers.count, outDuration,
                          silenceCuts > 0 ? String(format: " (%d silent parts removed, %.2f s)", silenceCuts, silenceRemoved) : "")
        if a.has("--dry-run") {
            console.result(text: "Dry run, nothing written. \(text)\nWould write: \(output.path)", json: summary)
            return
        }
        try await export(layers: loaded.layers, media: loaded.media, format: loaded.format, to: output, console: console)
        summary["elapsedSeconds"] = round3(Date().timeIntervalSince(started))
        console.result(text: "Wrote \(output.path)\n\(text)\nFormat: \(loaded.format.formatSummary)", json: summary)
    }

    static func path(_ ctx: DecodingError.Context) -> String {
        let p = ctx.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        return p.isEmpty ? "the top level" : String(p.drop(while: { $0 == "." }))
    }

    // MARK: Output

    static let containers = ["mp4", "mov", "m4v"]

    static func outputURL(_ requested: String?, defaultFor format: MediaItem, sources: [MediaItem],
                          overwrite: Bool, dryRun: Bool) throws -> URL {
        let url: URL
        if let r = requested {
            url = URL(fileURLWithPath: (r as NSString).expandingTildeInPath).standardizedFileURL
        } else {
            let ext = containers.contains(format.fileExtension) ? format.fileExtension : "mov"
            url = format.originalURL.deletingLastPathComponent()
                .appendingPathComponent(format.originalURL.deletingPathExtension().lastPathComponent + " (edited)." + ext)
        }
        let ext = url.pathExtension.lowercased()
        guard containers.contains(ext) else {
            throw CLIError.usage("The output must end in .mp4, .mov or .m4v (got '\(url.lastPathComponent)').")
        }
        let real = url.resolvingSymlinksInPath().path
        if sources.contains(where: { $0.originalURL.resolvingSymlinksInPath().path == real }) {
            throw CLIError.usage("The output can't be one of the inputs: \(url.path)")
        }
        guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) else {
            throw CLIError.usage("The output folder doesn't exist: \(url.deletingLastPathComponent().path)")
        }
        if !overwrite, !dryRun, FileManager.default.fileExists(atPath: url.path) {
            throw CLIError.usage("\(url.path) already exists. Pass --overwrite (-y) to replace it, or choose another -o path.")
        }
        return url
    }

    /// Renders to a temporary file next to the output, then moves it into place.
    static func export(layers: [Layer], media: [UUID: MediaItem], format: MediaItem, to url: URL, console: Console) async throws {
        guard format.video != nil else {
            throw CLIError.input("\(format.name) has no video track. SilenceCut exports video files; its format is copied from the first input (or the project's formatFrom).")
        }
        if url.pathExtension.lowercased() != format.fileExtension {
            console.warn("The source is .\(format.fileExtension) but the output is .\(url.pathExtension); codecs that don't fit the new container are converted.")
        }
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).silencecut-\(ProcessInfo.processInfo.processIdentifier).\(url.pathExtension)")
        let exporter = Exporter()
        Interrupt.shared.add {
            exporter.cancel()
            try? FileManager.default.removeItem(at: tmp)
        }
        console.resetProgress()
        do {
            try await exporter.run(layers: layers, media: media, project: format, to: tmp) { p in
                console.progress("Exporting", p)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw CLIError.failed("Export failed: \(error.localizedDescription)")
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.moveItem(at: tmp, to: url)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw CLIError.failed("Could not write \(url.path): \(error.localizedDescription)")
        }
    }
}
