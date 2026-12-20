import AppKit
import AVFoundation
import VideoToolbox

/// A piece of a source file placed on the timeline.
struct Clip: Identifiable, Equatable {
    var id = UUID()
    var mediaID: UUID
    /// Where the clip starts inside its source file (seconds).
    var sourceStart: Double
    var duration: Double
    /// Where the clip sits on the timeline (seconds).
    var start: Double

    var end: Double { start + duration }
    var sourceEnd: Double { sourceStart + duration }
}

/// A timeline track. layers[0] is drawn on top of every other layer.
struct Layer: Identifiable, Equatable {
    var id = UUID()
    var name: String
    var clips: [Clip] = []
    var muted = false
    var hidden = false
}

// MARK: - Source format description

struct VideoInfo {
    let track: AVAssetTrack
    let naturalSize: CGSize
    let transform: CGAffineTransform
    let frameDuration: CMTime
    let fps: Double
    let bitrate: Float
    let codec: AVVideoCodecType
    let codecName: String
    let profileLevel: String?
    let bitsPerComponent: Int
    let colorPrimaries: String?
    let transferFunction: String?
    let yCbCrMatrix: String?

    /// Transform that maps the natural frame into an upright frame whose origin is (0,0).
    var uprightTransform: CGAffineTransform {
        let r = CGRect(origin: .zero, size: naturalSize).applying(transform)
        return transform.concatenating(CGAffineTransform(translationX: -r.minX, y: -r.minY))
    }

    var uprightSize: CGSize {
        let r = CGRect(origin: .zero, size: naturalSize).applying(transform)
        return CGSize(width: abs(r.width.rounded()), height: abs(r.height.rounded()))
    }

    var isTenBit: Bool { bitsPerComponent > 8 }

    /// AVAssetWriter settings that reproduce the source encoding.
    func writerSettings(level: Int) -> [String: Any] {
        var s: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: Int(naturalSize.width.rounded()),
            AVVideoHeightKey: Int(naturalSize.height.rounded()),
        ]
        let isLongGOP = codec == .h264 || codec == .hevc
        if level >= 1, isLongGOP {
            var c: [String: Any] = [
                AVVideoAverageBitRateKey: Int(bitrate > 0 ? bitrate : Float(naturalSize.width * naturalSize.height) * Float(fps) * 0.12),
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                AVVideoMaxKeyFrameIntervalKey: max(1, Int((fps * 2).rounded())),
            ]
            if level >= 2, let p = profileLevel { c[AVVideoProfileLevelKey] = p }
            s[AVVideoCompressionPropertiesKey] = c
        }
        if level >= 2, let p = colorPrimaries, let t = transferFunction, let m = yCbCrMatrix {
            s[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: p,
                AVVideoTransferFunctionKey: t,
                AVVideoYCbCrMatrixKey: m,
            ]
        }
        return s
    }

    var summary: String {
        let fpsText = abs(fps - fps.rounded()) < 0.01 ? String(format: "%.0f", fps) : String(format: "%.2f", fps)
        let mbps = bitrate > 0 ? String(format: " · %.1f Mbps", bitrate / 1_000_000) : ""
        let size = uprightSize
        return "\(Int(size.width))×\(Int(size.height)) · \(fpsText) fps · \(codecName)\(isTenBit ? " 10-bit" : "")\(mbps)"
    }
}

struct AudioInfo {
    let track: AVAssetTrack
    let formatID: AudioFormatID
    let sampleRate: Double
    let channels: Int
    let bitrate: Float
    let bitsPerChannel: Int
    let isFloat: Bool
    let isBigEndian: Bool
    let layoutData: Data?

    static func fallback(track: AVAssetTrack) -> AudioInfo {
        AudioInfo(track: track, formatID: kAudioFormatMPEG4AAC, sampleRate: 48000, channels: 2, bitrate: 192_000,
                  bitsPerChannel: 0, isFloat: false, isBigEndian: false, layoutData: nil)
    }

    private var isPCM: Bool { formatID == kAudioFormatLinearPCM }

    /// What the reader should hand to the writer (uncompressed).
    func readerSettings() -> [String: Any] {
        var s: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMIsNonInterleaved: false,
        ]
        if isPCM {
            s[AVLinearPCMBitDepthKey] = bitsPerChannel
            s[AVLinearPCMIsFloatKey] = isFloat
            s[AVLinearPCMIsBigEndianKey] = isBigEndian
        } else {
            s[AVLinearPCMBitDepthKey] = 32
            s[AVLinearPCMIsFloatKey] = true
            s[AVLinearPCMIsBigEndianKey] = false
        }
        if channels > 2, let layoutData { s[AVChannelLayoutKey] = layoutData }
        return s
    }

    /// AVAssetWriter settings that reproduce the source audio encoding.
    func writerSettings() -> [String: Any] {
        var s: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels]
        switch formatID {
        case kAudioFormatLinearPCM:
            s[AVFormatIDKey] = kAudioFormatLinearPCM
            s[AVLinearPCMBitDepthKey] = bitsPerChannel
            s[AVLinearPCMIsFloatKey] = isFloat
            s[AVLinearPCMIsBigEndianKey] = isBigEndian
            s[AVLinearPCMIsNonInterleaved] = false
        case kAudioFormatAppleLossless:
            s[AVFormatIDKey] = kAudioFormatAppleLossless
            s[AVEncoderBitDepthHintKey] = bitsPerChannel > 0 ? bitsPerChannel : 16
        default:
            let id = (formatID == kAudioFormatMPEG4AAC_HE || formatID == kAudioFormatMPEG4AAC_HE_V2) ? formatID : kAudioFormatMPEG4AAC
            s[AVFormatIDKey] = id
            s[AVEncoderBitRateKey] = aacBitrate()
        }
        if channels > 2, let layoutData { s[AVChannelLayoutKey] = layoutData }
        return s
    }

    private func aacBitrate() -> Int {
        let wanted = bitrate > 0 ? Int(bitrate) : 96_000 * min(channels, 2)
        let (lo, hi): (Int, Int)
        switch channels {
        case 1: (lo, hi) = (32_000, 160_000)
        case 2: (lo, hi) = (64_000, 320_000)
        default: (lo, hi) = (32_000 * channels, 160_000 * channels)
        }
        // AAC encoders accept round steps; snap to the nearest 8 kbps.
        let clamped = min(hi, max(lo, wanted))
        return (clamped + 4_000) / 8_000 * 8_000
    }

    var summary: String {
        let codec: String
        switch formatID {
        case kAudioFormatLinearPCM: codec = "PCM \(bitsPerChannel)-bit"
        case kAudioFormatAppleLossless: codec = "ALAC"
        case kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: codec = "HE-AAC"
        case kAudioFormatMPEG4AAC: codec = "AAC"
        default: codec = "AAC (converted)"
        }
        let ch = channels == 1 ? "Mono" : channels == 2 ? "Stereo" : "\(channels) ch"
        let kbps = (formatID != kAudioFormatLinearPCM && bitrate > 0) ? " \(Int(bitrate / 1000)) kbps" : ""
        return "\(codec) \(String(format: "%g", sampleRate / 1000)) kHz \(ch)\(kbps)"
    }
}

// MARK: - Imported media

final class MediaItem: Identifiable, @unchecked Sendable {
    let id = UUID()
    /// The file the user imported. Kept for display, default export names and project files.
    let originalURL: URL
    /// What AVFoundation reads: `originalURL`, or a cached MP4 made from it (see `MediaSource`).
    let url: URL
    let asset: AVURLAsset
    let duration: Double
    let video: VideoInfo?
    let audio: AudioInfo?

    // Filled in asynchronously after import (main thread only).
    var envelope: [Float] = []          // RMS level per window
    let envelopeRate: Double = 100      // windows per second
    var audioAnalyzed = false
    var thumbnails: [NSImage] = []
    var thumbInterval: Double = 1

    /// True when the imported container (MKV, WebM, …) was converted to a cached MP4.
    var isConverted: Bool { url != originalURL }

    var name: String { originalURL.lastPathComponent }
    /// The container an export is written in (MP4 for converted sources).
    var fileExtension: String { url.pathExtension.lowercased() }
    /// The container of the imported file, as shown in the UI ("MKV").
    var sourceExtension: String { originalURL.pathExtension.lowercased() }
    var displaySize: CGSize { video?.uprightSize ?? CGSize(width: 16, height: 9) }

    private init(originalURL: URL, url: URL, asset: AVURLAsset, duration: Double, video: VideoInfo?, audio: AudioInfo?) {
        self.originalURL = originalURL
        self.url = url
        self.asset = asset
        self.duration = duration
        self.video = video
        self.audio = audio
    }

    var formatSummary: String {
        [video?.summary, audio?.summary, fileExtension.uppercased()].compactMap { $0 }.joined(separator: " · ")
    }

    func thumbnail(at t: Double) -> NSImage? {
        guard !thumbnails.isEmpty else { return nil }
        let i = min(thumbnails.count - 1, max(0, Int(t / thumbInterval)))
        return thumbnails[i]
    }

    /// Loudest RMS value between two source times.
    func peak(from t0: Double, to t1: Double) -> Float {
        guard !envelope.isEmpty else { return 0 }
        let i0 = max(0, Int(t0 * envelopeRate))
        let i1 = min(envelope.count, max(i0 + 1, Int((t1 * envelopeRate).rounded(.up))))
        guard i0 < i1 else { return 0 }
        var m: Float = 0
        for i in i0..<i1 where envelope[i] > m { m = envelope[i] }
        return m
    }

    static func load(url: URL, status: @escaping @Sendable (String) -> Void = { _ in }) async throws -> MediaItem {
        let prepared = try await MediaSource.prepare(url, status: status)
        let asset = AVURLAsset(url: prepared.playable, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration).seconds
        let vTrack = try await asset.loadTracks(withMediaType: .video).first
        let aTrack = try await asset.loadTracks(withMediaType: .audio).first
        guard vTrack != nil || aTrack != nil, duration > 0 else {
            throw NSError(domain: "SilenceCut", code: 1, userInfo: [NSLocalizedDescriptionKey: "The file has no playable video or audio."])
        }
        let video = try await vTrack.asyncMap(loadVideo)
        let audio = try await aTrack.asyncMap(loadAudio)
        return MediaItem(originalURL: url, url: prepared.playable, asset: asset, duration: duration, video: video, audio: audio)
    }

    private static func loadVideo(_ t: AVAssetTrack) async throws -> VideoInfo {
        let (size, transform, nominal, minFD, rate, fds) = try await t.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .minFrameDuration, .estimatedDataRate, .formatDescriptions)
        let fd = fds.first
        let sub = fd.map { CMFormatDescriptionGetMediaSubType($0) } ?? 0
        let ext = fd.flatMap { CMFormatDescriptionGetExtensions($0) as? [String: Any] } ?? [:]

        let (codec, name) = codecFor(fourCC: sub)
        let bits = (ext[kCMFormatDescriptionExtension_BitsPerComponent as String] as? NSNumber)?.intValue ?? 8

        // Frame rate: snap to the broadcast rational when close to one.
        var fps = Double(nominal)
        var frameDuration: CMTime
        let standards: [(Double, CMTime)] = [
            (23.976, CMTime(value: 1001, timescale: 24000)), (29.97, CMTime(value: 1001, timescale: 30000)),
            (59.94, CMTime(value: 1001, timescale: 60000)), (47.952, CMTime(value: 1001, timescale: 48000)),
        ]
        if let s = standards.first(where: { abs($0.0 - fps) < 0.02 }) {
            frameDuration = s.1
        } else if fps > 0 {
            let r = max(1, Int32(fps.rounded()))
            frameDuration = CMTime(value: 1, timescale: r)
        } else if minFD.isValid, minFD.seconds > 0 {
            frameDuration = minFD
        } else {
            frameDuration = CMTime(value: 1, timescale: 30)
        }
        fps = 1 / frameDuration.seconds

        var profile: String?
        if codec == .h264,
           let atoms = ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any],
           let avcC = atoms["avcC"] as? Data, avcC.count > 1 {
            switch avcC[avcC.startIndex + 1] {
            case 66: profile = AVVideoProfileLevelH264BaselineAutoLevel
            case 77: profile = AVVideoProfileLevelH264MainAutoLevel
            default: profile = AVVideoProfileLevelH264HighAutoLevel
            }
        } else if codec == .hevc {
            profile = bits > 8 ? (kVTProfileLevel_HEVC_Main10_AutoLevel as String) : (kVTProfileLevel_HEVC_Main_AutoLevel as String)
        }

        return VideoInfo(
            track: t, naturalSize: size, transform: transform, frameDuration: frameDuration, fps: fps,
            bitrate: rate, codec: codec, codecName: name, profileLevel: profile, bitsPerComponent: bits,
            colorPrimaries: ext[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String,
            transferFunction: ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String,
            yCbCrMatrix: ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String)
    }

    private static func codecFor(fourCC: FourCharCode) -> (AVVideoCodecType, String) {
        switch fourCC.fourCCString {
        case "avc1", "avc3": return (.h264, "H.264")
        case "hvc1", "hev1", "dvh1", "dvhe", "muha": return (.hevc, "HEVC")
        case "apcn": return (.proRes422, "ProRes 422")
        case "apch": return (.proRes422HQ, "ProRes 422 HQ")
        case "apcs": return (.proRes422LT, "ProRes 422 LT")
        case "apco": return (.proRes422Proxy, "ProRes 422 Proxy")
        case "ap4h", "ap4x": return (.proRes4444, "ProRes 4444")
        case "jpeg": return (.jpeg, "Motion JPEG")
        default: return (.h264, "H.264 (from \(fourCC.fourCCString))")
        }
    }

    private static func loadAudio(_ t: AVAssetTrack) async throws -> AudioInfo {
        let (fds, rate) = try await t.load(.formatDescriptions, .estimatedDataRate)
        guard let fd = fds.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee else {
            return .fallback(track: t)
        }
        var layoutSize = 0
        var layoutData: Data?
        if let p = CMAudioFormatDescriptionGetChannelLayout(fd, sizeOut: &layoutSize), layoutSize > 0 {
            layoutData = Data(bytes: p, count: layoutSize)
        }
        let flags = asbd.mFormatFlags
        return AudioInfo(
            track: t, formatID: asbd.mFormatID, sampleRate: asbd.mSampleRate > 0 ? asbd.mSampleRate : 48000,
            channels: max(1, Int(asbd.mChannelsPerFrame)), bitrate: rate, bitsPerChannel: Int(asbd.mBitsPerChannel),
            isFloat: flags & kAudioFormatFlagIsFloat != 0, isBigEndian: flags & kAudioFormatFlagIsBigEndian != 0,
            layoutData: layoutData)
    }
}

extension FourCharCode {
    var fourCCString: String {
        let bytes = [UInt8(self >> 24 & 0xff), UInt8(self >> 16 & 0xff), UInt8(self >> 8 & 0xff), UInt8(self & 0xff)]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }
}

extension Optional {
    func asyncMap<T>(_ f: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let v = self else { return nil }
        return try await f(v)
    }
}

extension Double {
    var cmTime: CMTime { CMTime(seconds: self, preferredTimescale: 60000) }
}
