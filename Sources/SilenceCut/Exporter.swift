import AVFoundation
import UniformTypeIdentifiers

/// Renders the timeline and re-encodes it with the same codec, resolution, frame rate,
/// bitrate, colour, rotation, audio format and container as the project's source video.
final class Exporter: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }

    static func fileType(forExtension ext: String) -> AVFileType {
        switch ext.lowercased() {
        case "mp4": return .mp4
        case "m4v": return .m4v
        case "m4a": return .m4a
        default: return .mov
        }
    }

    func run(layers: [Layer], media: [UUID: MediaItem], project: MediaItem, to url: URL,
             progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let vf = project.video else { throw message("The first imported file has no video track.") }
        try? FileManager.default.removeItem(at: url)

        let built = CompositionBuilder.build(layers: layers, media: media, project: vf, forExport: true)
        let comp = built.composition
        let total = max(0.001, comp.duration.seconds)
        guard comp.duration > .zero else { throw message("The timeline is empty.") }

        let reader = try AVAssetReader(asset: comp)
        let writer = try AVAssetWriter(outputURL: url, fileType: Self.fileType(forExtension: url.pathExtension))
        writer.shouldOptimizeForNetworkUse = true

        struct Pair { let output: AVAssetReaderOutput; let input: AVAssetWriterInput; let isVideo: Bool }
        var pairs: [Pair] = []

        // Video
        let vTracks = comp.tracks(withMediaType: .video)
        if !vTracks.isEmpty {
            let pixel = vf.isTenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let out = AVAssetReaderVideoCompositionOutput(videoTracks: vTracks, videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixel])
            out.videoComposition = built.videoComposition
            out.alwaysCopiesSampleData = false
            guard reader.canAdd(out) else { throw message("Could not read the video.") }
            reader.add(out)

            // Use the most faithful settings the encoder accepts.
            guard let settings = [2, 1, 0].lazy.map({ vf.writerSettings(level: $0) })
                .first(where: { writer.canApply(outputSettings: $0, forMediaType: .video) }) else {
                throw message("This Mac cannot encode \(vf.codecName).")
            }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.transform = vf.transform
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw message("Could not write \(vf.codecName) to this file type.") }
            writer.add(input)
            pairs.append(Pair(output: out, input: input, isVideo: true))
        }

        // Audio (mixed down from every unmuted layer)
        let aTracks = comp.tracks(withMediaType: .audio)
        if !aTracks.isEmpty {
            let af = project.audio ?? AudioInfo.fallback(track: aTracks[0])
            let out = AVAssetReaderAudioMixOutput(audioTracks: aTracks, audioSettings: af.readerSettings())
            out.alwaysCopiesSampleData = false
            guard reader.canAdd(out) else { throw message("Could not read the audio.") }
            reader.add(out)
            var settings = af.writerSettings()
            if !writer.canApply(outputSettings: settings, forMediaType: .audio) {
                settings = AudioInfo.fallback(track: aTracks[0]).writerSettings()
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw message("Could not write the audio.") }
            writer.add(input)
            pairs.append(Pair(output: out, input: input, isVideo: false))
        }

        guard writer.startWriting() else { throw writer.error ?? message("Could not start writing.") }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? message("Could not start reading.")
        }
        writer.startSession(atSourceTime: .zero)

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let group = DispatchGroup()
            for (i, pair) in pairs.enumerated() {
                group.enter()
                let queue = DispatchQueue(label: "silencecut.export.\(i)")
                var done = false
                let finish = {
                    guard !done else { return }
                    done = true
                    pair.input.markAsFinished()
                    group.leave()
                }
                pair.input.requestMediaDataWhenReady(on: queue) { [self] in
                    while !done && pair.input.isReadyForMoreMediaData {
                        if isCancelled || reader.status == .failed || writer.status == .failed { finish(); return }
                        guard let sb = pair.output.copyNextSampleBuffer() else { finish(); return }
                        if !pair.input.append(sb) { finish(); return }
                        if pair.isVideo {
                            progress(min(1, CMSampleBufferGetPresentationTimeStamp(sb).seconds / total))
                        }
                    }
                }
            }
            group.notify(queue: .global()) { [self] in
                if isCancelled {
                    reader.cancelReading()
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: url)
                    cont.resume(throwing: CancellationError())
                } else if reader.status == .failed {
                    writer.cancelWriting()
                    cont.resume(throwing: reader.error ?? self.message("Reading failed."))
                } else if writer.status == .failed {
                    reader.cancelReading()
                    cont.resume(throwing: writer.error ?? self.message("Writing failed."))
                } else {
                    writer.finishWriting {
                        if writer.status == .completed {
                            progress(1)
                            cont.resume()
                        } else {
                            cont.resume(throwing: writer.error ?? self.message("Writing failed."))
                        }
                    }
                }
            }
        }
    }

    private func message(_ s: String) -> NSError {
        NSError(domain: "SilenceCut", code: 2, userInfo: [NSLocalizedDescriptionKey: s])
    }
}
