import Foundation

/// A time in a project file: a number of seconds, or a string such as "1:23.5" or "500ms".
struct TimeValue: Codable {
    var seconds: Double

    init(_ s: Double) { seconds = s }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) {
            seconds = d
        } else if let s = try? c.decode(String.self), let d = CLITime.parse(s) {
            seconds = d
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Expected seconds (e.g. 12.5) or a time string (e.g. \"1:02.5\").")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode((seconds * 1_000_000).rounded() / 1_000_000)
    }
}

/// `"removeSilence": true` or `"removeSilence": { "threshold": -35, ... }` on a layer.
struct SilenceOptions: Codable {
    var threshold: Double?
    var minSilence: TimeValue?
    var marginBefore: TimeValue?
    var marginAfter: TimeValue?
    var margin: TimeValue?
    var closeGaps: Bool?

    init(from decoder: Decoder) throws {
        if let c = try? decoder.singleValueContainer(), let b = try? c.decode(Bool.self) {
            guard b else { throw SilenceOptions.disabled }
            return
        }
        let k = try decoder.container(keyedBy: CodingKeys.self)
        threshold = try k.decodeIfPresent(Double.self, forKey: .threshold)
        minSilence = try k.decodeIfPresent(TimeValue.self, forKey: .minSilence)
        marginBefore = try k.decodeIfPresent(TimeValue.self, forKey: .marginBefore)
        marginAfter = try k.decodeIfPresent(TimeValue.self, forKey: .marginAfter)
        margin = try k.decodeIfPresent(TimeValue.self, forKey: .margin)
        closeGaps = try k.decodeIfPresent(Bool.self, forKey: .closeGaps)
    }

    struct Disabled: Error {}
    static let disabled = Disabled()

    func settings() -> SilenceSettings {
        var s = SilenceSettings.cliDefaults
        if let v = threshold { s.thresholdDB = v }
        if let v = minSilence { s.minSilence = v.seconds }
        if let v = margin { s.marginBefore = v.seconds; s.marginAfter = v.seconds }
        if let v = marginBefore { s.marginBefore = v.seconds }
        if let v = marginAfter { s.marginAfter = v.seconds }
        if let v = closeGaps { s.closeGaps = v }
        return s
    }
}

struct ProjectClip: Codable {
    var source: String
    var `in`: TimeValue?
    var out: TimeValue?
    var at: TimeValue?
}

struct ProjectLayer: Codable {
    var name: String?
    var muted: Bool?
    var hidden: Bool?
    var closeGaps: Bool?
    var removeSilence: SilenceOptions?
    var clips: [ProjectClip]

    init(name: String?, muted: Bool?, hidden: Bool?, clips: [ProjectClip]) {
        self.name = name
        self.muted = muted
        self.hidden = hidden
        self.clips = clips
    }

    init(from decoder: Decoder) throws {
        let k = try decoder.container(keyedBy: CodingKeys.self)
        name = try k.decodeIfPresent(String.self, forKey: .name)
        muted = try k.decodeIfPresent(Bool.self, forKey: .muted)
        hidden = try k.decodeIfPresent(Bool.self, forKey: .hidden)
        closeGaps = try k.decodeIfPresent(Bool.self, forKey: .closeGaps)
        do {
            removeSilence = try k.decodeIfPresent(SilenceOptions.self, forKey: .removeSilence)
        } catch is SilenceOptions.Disabled {
            removeSilence = nil
        }
        clips = try k.decodeIfPresent([ProjectClip].self, forKey: .clips) ?? []
    }
}

/// The JSON project format read by `silencecut render` and written by `--project-out`.
struct ProjectFile: Codable {
    var version: Int?
    /// File whose format the export copies. Default: the first clip's source.
    var formatFrom: String?
    /// Close the gaps on every layer before rendering.
    var closeGaps: Bool?
    /// layers[0] is the top layer (drawn over the others).
    var layers: [ProjectLayer]
}

extension SilenceSettings {
    /// The editor's factory defaults. The command line never reads the app's saved settings.
    static var cliDefaults: SilenceSettings {
        SilenceSettings(thresholdDB: -40, minSilence: 0.5, marginBefore: 0.15, marginAfter: 0.2, closeGaps: true)
    }
}

enum ProjectIO {
    struct Loaded {
        var layers: [Layer]
        var media: [UUID: MediaItem]
        var format: MediaItem
        var silenceLayers: [(Int, SilenceSettings)]
        var closeGapsLayers: Set<Int>
    }

    /// Reads a project, loads every source and builds the timeline (silence removal and gap
    /// closing are returned separately so they run after audio analysis).
    static func load(_ project: ProjectFile, baseDir: URL) async throws -> Loaded {
        guard !project.layers.isEmpty else { throw CLIError.input("The project has no layers.") }
        var byPath: [String: MediaItem] = [:]
        var order: [String] = []
        func resolve(_ p: String) -> URL {
            let expanded = (p as NSString).expandingTildeInPath
            return expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : baseDir.appendingPathComponent(expanded)
        }
        func item(_ p: String) async throws -> MediaItem {
            let url = resolve(p).standardizedFileURL
            if let m = byPath[url.path] { return m }
            guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError.input("Source not found: \(url.path)") }
            do {
                let m = try await MediaItem.load(url: url)
                byPath[url.path] = m
                order.append(url.path)
                return m
            } catch {
                throw CLIError.input("Could not open \(url.path): \(error.localizedDescription)")
            }
        }

        var layers: [Layer] = []
        var silence: [(Int, SilenceSettings)] = []
        var close: Set<Int> = []
        for (li, pl) in project.layers.enumerated() {
            var layer = Layer(name: pl.name ?? "Layer \(li + 1)")
            layer.muted = pl.muted ?? false
            layer.hidden = pl.hidden ?? false
            var cursor = 0.0
            for (ci, pc) in pl.clips.enumerated() {
                let m = try await item(pc.source)
                let a = pc.in?.seconds ?? 0
                var b = pc.out?.seconds ?? m.duration
                let at = pc.at?.seconds ?? cursor
                let label = "layers[\(li)].clips[\(ci)]"
                guard a >= 0, at >= 0 else { throw CLIError.input("\(label): times can't be negative.") }
                if b > m.duration { b = m.duration }
                guard b - a > 0.001 else {
                    throw CLIError.input("\(label): \"out\" (\(fmt(b))) must be after \"in\" (\(fmt(a))) and inside the source (\(fmt(m.duration)) s).")
                }
                layer.clips.append(Clip(mediaID: m.id, sourceStart: a, duration: b - a, start: at))
                cursor = at + (b - a)
            }
            let sorted = layer.clips.sorted { $0.start < $1.start }
            for (x, y) in zip(sorted, sorted.dropFirst()) where y.start < x.end - 0.001 {
                throw CLIError.input("Layer \(li) (\(layer.name)): clips overlap at \(fmt(y.start)) s. Put overlapping clips on different layers.")
            }
            layers.append(layer)
            if let s = pl.removeSilence { silence.append((li, s.settings())) }
            if pl.closeGaps ?? project.closeGaps ?? false { close.insert(li) }
        }

        let format: MediaItem
        if let f = project.formatFrom {
            format = try await item(f)
        } else if let first = order.first, let m = byPath[first] {
            format = m
        } else {
            throw CLIError.input("The project has no clips.")
        }
        var media: [UUID: MediaItem] = [:]
        for m in byPath.values { media[m.id] = m }
        return Loaded(layers: layers, media: media, format: format, silenceLayers: silence, closeGapsLayers: close)
    }

    /// Writes the timeline as a project file (absolute source paths).
    static func save(layers: [Layer], media: [UUID: MediaItem], format: MediaItem, to url: URL) throws {
        let p = ProjectFile(
            version: 1, formatFrom: format.originalURL.path, closeGaps: nil,
            layers: layers.map { l in
                ProjectLayer(name: l.name, muted: l.muted ? true : nil, hidden: l.hidden ? true : nil,
                             clips: l.clips.sorted { $0.start < $1.start }.compactMap { c in
                                 guard let m = media[c.mediaID] else { return nil }
                                 return ProjectClip(source: m.originalURL.path, in: TimeValue(c.sourceStart),
                                                    out: TimeValue(c.sourceEnd), at: TimeValue(c.start))
                             })
            })
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(p).write(to: url)
    }

    private static func fmt(_ t: Double) -> String { String(format: "%.3f", t) }
}
