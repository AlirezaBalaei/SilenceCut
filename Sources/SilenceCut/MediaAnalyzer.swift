import AppKit
import AVFoundation

enum MediaAnalyzer {
    /// RMS level of the audio track in 10 ms windows (mono mixdown).
    static func envelope(asset: AVAsset, track: AVAssetTrack, rate: Double) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let sampleRate = 16_000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }

        let window = Int(sampleRate / rate)
        var result: [Float] = []
        var sum: Float = 0
        var count = 0
        var samples: [Float] = []

        while let sb = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sb),
                  let fd = CMSampleBufferGetFormatDescription(sb),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee else { continue }
            let channels = max(1, Int(asbd.mChannelsPerFrame))
            let length = CMBlockBufferGetDataLength(block)
            let n = length / MemoryLayout<Float>.size
            if samples.count < n { samples = [Float](repeating: 0, count: n) }
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * MemoryLayout<Float>.size, destination: raw.baseAddress!)
            }
            var i = 0
            while i + channels <= n {
                var v: Float = 0
                for c in 0..<channels { v += samples[i + c] }
                v /= Float(channels)
                sum += v * v
                count += 1
                if count == window {
                    result.append(sqrt(sum / Float(count)))
                    sum = 0
                    count = 0
                }
                i += channels
            }
        }
        if count > 0 { result.append(sqrt(sum / Float(count))) }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return result
    }
}

// MARK: - Silence detection

struct SilenceSettings {
    var thresholdDB: Double
    var minSilence: Double
    var marginBefore: Double
    var marginAfter: Double
    var closeGaps: Bool

    static let defaults: [String: Any] = [
        "silenceThresholdDB": -40.0,
        "minSilenceDuration": 0.5,
        "marginBefore": 0.15,
        "marginAfter": 0.2,
        "closeGaps": true,
    ]

    static func registerDefaults() { UserDefaults.standard.register(defaults: defaults) }

    static var current: SilenceSettings {
        let d = UserDefaults.standard
        return SilenceSettings(
            thresholdDB: d.double(forKey: "silenceThresholdDB"),
            minSilence: d.double(forKey: "minSilenceDuration"),
            marginBefore: d.double(forKey: "marginBefore"),
            marginAfter: d.double(forKey: "marginAfter"),
            closeGaps: d.bool(forKey: "closeGaps"))
    }
}

enum SilenceDetector {
    /// The parts of the source range [s, e] that should be kept, in source time,
    /// with the configured margin left around every non-silent part.
    static func keepRanges(envelope: [Float], rate: Double, from s: Double, to e: Double,
                           settings: SilenceSettings, frame: Double) -> [(Double, Double)] {
        guard e > s else { return [] }
        let threshold = Float(pow(10, settings.thresholdDB / 20))
        let i0 = max(0, Int((s * rate).rounded(.down)))
        let i1 = min(envelope.count, Int((e * rate).rounded(.up)))

        // 1. Runs of loud windows.
        var runs: [(Double, Double)] = []
        var runStart: Int?
        if i0 < i1 {
            for i in i0..<i1 {
                let loud = envelope[i] >= threshold
                if loud, runStart == nil { runStart = i }
                if !loud, let r = runStart {
                    runs.append((Double(r) / rate, Double(i) / rate))
                    runStart = nil
                }
            }
        }
        if let r = runStart { runs.append((Double(r) / rate, Double(i1) / rate)) }
        guard !runs.isEmpty else { return [] }

        // 2. Silences shorter than the minimum are not cut.
        var merged: [(Double, Double)] = []
        for r in runs {
            if let last = merged.last, r.0 - last.1 < settings.minSilence {
                merged[merged.count - 1].1 = r.1
            } else {
                merged.append(r)
            }
        }
        if merged[0].0 - s < settings.minSilence { merged[0].0 = s }
        if e - merged[merged.count - 1].1 < settings.minSilence { merged[merged.count - 1].1 = e }

        // 3. Margins around speech, then merge whatever now overlaps.
        var padded: [(Double, Double)] = []
        for r in merged {
            var a = max(s, r.0 - settings.marginBefore)
            var b = min(e, r.1 + settings.marginAfter)
            // Snap to whole frames of the source.
            a = max(s, (a / frame).rounded(.down) * frame)
            b = min(e, (b / frame).rounded(.up) * frame)
            if let last = padded.last, a <= last.1 + frame / 2 {
                padded[padded.count - 1].1 = max(last.1, b)
            } else if b - a >= frame {
                padded.append((a, b))
            }
        }
        return padded
    }
}
