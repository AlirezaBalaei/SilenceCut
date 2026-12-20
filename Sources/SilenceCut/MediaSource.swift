import AVFoundation
import CryptoKit
import Foundation

/// AVFoundation cannot open some containers (MKV, WebM, many AVI files). For those the file is
/// remuxed — or, if macOS can't decode its codecs, converted — once with ffmpeg into a cached MP4,
/// and the editor works on that copy. The original file is never touched.
enum MediaSource {
    struct Prepared {
        /// A file AVFoundation can read: the original, or the cached conversion.
        let playable: URL
        let converted: Bool
    }

    static func prepare(_ url: URL, status: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Prepared {
        if await canOpen(url) { return Prepared(playable: url, converted: false) }

        let ext = url.pathExtension.lowercased()
        guard let ffmpeg = findTool("ffmpeg") else {
            if ["mp4", "mov", "m4v", "m4a", "mp3", "wav", "aif", "aiff", "caf", "aac", "m4b", "3gp"].contains(ext) {
                throw message("macOS can't open \(url.lastPathComponent). The file may be damaged or use a codec this Mac doesn't support.")
            }
            throw message("macOS can't read \(ext.uppercased()) files. Install ffmpeg with “brew install ffmpeg” to convert it, then import again.")
        }

        pruneCache()
        let probe = await probe(url, ffmpeg: ffmpeg)
        let target = try cacheURL(for: url, probe: probe)
        if FileManager.default.fileExists(atPath: target.path) {
            return Prepared(playable: target, converted: true)
        }

        status("Converting \(url.lastPathComponent) to MP4 — this happens once…")
        let tmp = target.deletingLastPathComponent()
            .appendingPathComponent(".\(target.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).\(target.pathExtension)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        var args = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-i", url.path]
        if probe.videoCodec != nil { args += ["-map", "0:v:0"] }
        if probe.audioCodec != nil { args += ["-map", "0:a:0?"] }

        switch probe.videoCodec {
        case "h264":
            args += ["-c:v", "copy"]
        case "hevc":
            args += ["-c:v", "copy", "-tag:v", "hvc1"]
        case nil:
            break
        default:
            args += ["-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p"]
        }

        if let audio = probe.audioCodec {
            if Probe.copyableAudio.contains(audio) {
                args += ["-c:a", "copy"]
            } else {
                args += ["-c:a", "aac", "-b:a", "192k"]
            }
        }

        args += ["-map_metadata", "0", "-movflags", "+faststart", "-progress", "pipe:1", "-nostats", tmp.path]

        let reporter = Progress(label: url.lastPathComponent, duration: probe.duration, status: status)
        let result = try await run(ffmpeg, args) { reporter.line($0) }
        let size = (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard result.exit == 0, size > 0 else {
            throw message("Could not convert \(url.lastPathComponent). \(result.error.isEmpty ? "ffmpeg failed." : result.error)")
        }
        if FileManager.default.fileExists(atPath: target.path) { try? FileManager.default.removeItem(at: target) }
        try FileManager.default.moveItem(at: tmp, to: target)
        return Prepared(playable: target, converted: true)
    }

    // MARK: What AVFoundation can read

    private static func canOpen(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let duration = try? await asset.load(.duration),
              duration.seconds.isFinite, duration.seconds > 0,
              (try? await asset.load(.isReadable)) == true else { return false }
        let video = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        return !video.isEmpty || !audio.isEmpty
    }

    // MARK: ffmpeg

    private struct Probe {
        var videoCodec: String?
        var audioCodec: String?
        var duration: Double = 0
        static let copyableAudio: Set<String> = [
            "aac", "alac", "mp3",
            "pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_f32le", "pcm_s16be", "pcm_s24be",
        ]
    }

    private static func probe(_ url: URL, ffmpeg: URL) async -> Probe {
        var p = Probe()
        guard let ffprobe = findTool("ffprobe", near: ffmpeg) else { return p }
        let args = ["-v", "error", "-print_format", "json", "-show_streams", "-show_format", url.path]
        let collector = LineCollector()
        guard (try? await run(ffprobe, args, onLine: { collector.line($0) }))?.exit == 0,
              let data = collector.text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streams = root["streams"] as? [[String: Any]] else { return p }
        for stream in streams {
            switch stream["codec_type"] as? String {
            case "video" where p.videoCodec == nil: p.videoCodec = stream["codec_name"] as? String
            case "audio" where p.audioCodec == nil: p.audioCodec = stream["codec_name"] as? String
            default: break
            }
        }
        if let format = root["format"] as? [String: Any], let d = (format["duration"] as? String).flatMap(Double.init) {
            p.duration = d
        }
        return p
    }

    /// Looks for a tool in the usual install locations, then on PATH. Apps started from Finder get a
    /// bare PATH, so Homebrew's folders are searched explicitly.
    private static func findTool(_ name: String, near sibling: URL? = nil) -> URL? {
        var dirs: [String] = []
        if let sibling { dirs.append(sibling.deletingLastPathComponent().path) }
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        dirs += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        for dir in dirs where seen.insert(dir).inserted {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    // MARK: Cache

    private static func cacheDirectory() -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SilenceCut/Converted", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func cacheURL(for url: URL, probe: Probe) throws -> URL {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let stamp = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let fingerprint = "\(url.path)|\(size)|\(stamp)|\(probe.videoCodec ?? "")|\(probe.audioCodec ?? "")"
        let digest = SHA256.hash(data: Data(fingerprint.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12)
        let base = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
            .prefix(60)
        // Audio-only files are MP4s without a video track; AVFoundation reads those fine.
        return cacheDirectory().appendingPathComponent("\(base)-\(digest).mp4")
    }

    /// Conversions of large files pile up; drop anything older than two weeks.
    private static func pruneCache() {
        let key = "SilenceCut.prunedConversionCache"
        guard (UserDefaults.standard.object(forKey: key) as? Date).map({ Date().timeIntervalSince($0) > 86_400 }) ?? true else { return }
        UserDefaults.standard.set(Date(), forKey: key)
        let dir = cacheDirectory()
        let cutoff = Date().addingTimeInterval(-14 * 86_400)
        for file in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }

    // MARK: Running ffmpeg

    /// Runs a tool to completion, feeding its stdout lines to `onLine`.
    private static func run(_ exe: URL, _ arguments: [String],
                            onLine: @escaping @Sendable (String) -> Void = { _ in }) async throws -> (exit: Int32, error: String) {
        let process = Process()
        process.executableURL = exe
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let lines = LineCollector(onLine)
        let errors = LineCollector()
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            lines.feed(data)
        }
        err.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            errors.feed(data)
        }

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { finished in continuation.resume(returning: finished.terminationStatus) }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil

        // ffmpeg's last error lines are the useful part.
        let tail = errors.text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.suffix(3).joined(separator: " ")
        return (status, tail)
    }
}

// MARK: - Helpers

private func message(_ text: String) -> NSError {
    NSError(domain: "SilenceCut", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
}

/// Collects a stream's bytes and splits them into lines.
private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private(set) var text = ""
    private let onLine: @Sendable (String) -> Void

    init(_ onLine: @escaping @Sendable (String) -> Void = { _ in }) { self.onLine = onLine }

    func feed(_ data: Data) {
        lock.lock()
        buffer.append(data)
        text += String(decoding: data, as: UTF8.self)
        var complete: [String] = []
        if let pending = String(data: buffer, encoding: .utf8), pending.contains("\n") {
            var parts = pending.components(separatedBy: "\n")
            buffer = Data((parts.popLast() ?? "").utf8)
            complete = parts
        }
        lock.unlock()
        for line in complete where !line.isEmpty { onLine(line) }
    }

    /// Appends a line read elsewhere (ffprobe JSON is written through this).
    func line(_ s: String) {
        lock.lock(); text += s + "\n"; lock.unlock()
    }
}

/// Turns ffmpeg's `-progress` output into percentage status messages, throttled.
private final class Progress: @unchecked Sendable {
    private let label: String
    private let total: Double
    private let status: @Sendable (String) -> Void
    private let lock = NSLock()
    private var last = Date.distantPast

    init(label: String, duration: Double, status: @escaping @Sendable (String) -> Void) {
        self.label = label
        self.total = duration
        self.status = status
    }

    func line(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard let eq = line.firstIndex(of: "=") else { return }
        let key = String(line[line.startIndex..<eq])
        let value = String(line[line.index(after: eq)...])
        let seconds: Double?
        switch key {
        case "out_time_us", "out_time_ms": seconds = (Double(value) ?? 0) / 1_000_000
        case "out_time": seconds = Self.seconds(value)
        default: return
        }
        guard let seconds, seconds > 0 else { return }
        lock.lock()
        let now = Date()
        guard now.timeIntervalSince(last) > 0.5 else { lock.unlock(); return }
        last = now
        lock.unlock()
        if total > 0 {
            let percent = min(99, Int(seconds / total * 100))
            status("Converting \(label) to MP4… \(percent)%")
        } else {
            status("Converting \(label) to MP4… \(Int(seconds)) s done")
        }
    }

    private static func seconds(_ hms: String) -> Double? {
        let parts = hms.split(separator: ":").map { Double($0) }
        guard let last = parts.last ?? nil else { return nil }
        switch parts.count {
        case 3: return (parts[0] ?? 0) * 3600 + (parts[1] ?? 0) * 60 + last
        case 2: return (parts[0] ?? 0) * 60 + last
        default: return last
        }
    }
}
