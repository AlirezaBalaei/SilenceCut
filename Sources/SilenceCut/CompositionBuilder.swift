import AVFoundation

struct BuiltComposition {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition?
}

enum CompositionBuilder {
    /// Turns the layers into an AVComposition.
    /// - forExport: frames are rendered in the project's *stored* orientation (the writer
    ///   re-applies the source rotation flag); the preview renders them upright.
    static func build(layers: [Layer], media: [UUID: MediaItem], project: VideoInfo?, forExport: Bool) -> BuiltComposition {
        let comp = AVMutableComposition()
        var videoLayers: [(AVMutableCompositionTrack, [Clip])] = []

        for layer in layers where !layer.hidden || !layer.muted {
            let clips = layer.clips.sorted { $0.start < $1.start }
            var vTrack: AVMutableCompositionTrack?
            var aTrack: AVMutableCompositionTrack?
            var vClips: [Clip] = []

            for clip in clips {
                guard let m = media[clip.mediaID] else { continue }
                let range = CMTimeRange(start: clip.sourceStart.cmTime, duration: clip.duration.cmTime)
                if !layer.hidden, let v = m.video {
                    if vTrack == nil { vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) }
                    if insert(range, of: v.track, into: vTrack!, at: clip.start) { vClips.append(clip) }
                }
                if !layer.muted, let a = m.audio {
                    if aTrack == nil { aTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) }
                    _ = insert(range, of: a.track, into: aTrack!, at: clip.start)
                }
            }
            if let vTrack { videoLayers.append((vTrack, vClips)) }
        }

        guard !videoLayers.isEmpty else { return BuiltComposition(composition: comp, videoComposition: nil) }

        let projectUpright = project?.uprightSize ?? CGSize(width: 1920, height: 1080)
        let vc = AVMutableVideoComposition()
        vc.frameDuration = project?.frameDuration ?? CMTime(value: 1, timescale: 30)
        vc.renderSize = forExport ? (project?.naturalSize ?? projectUpright) : projectUpright
        if let p = project, let prim = p.colorPrimaries, let tf = p.transferFunction, let mx = p.yCbCrMatrix {
            vc.colorPrimaries = prim
            vc.colorTransferFunction = tf
            vc.colorYCbCrMatrix = mx
        }
        let toStored = forExport ? (project?.uprightTransform.inverted() ?? .identity) : .identity

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: comp.duration)
        instruction.backgroundColor = CGColor(gray: 0, alpha: 1)
        instruction.layerInstructions = videoLayers.map { track, clips in
            let li = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
            for clip in clips {
                guard let v = media[clip.mediaID]?.video else { continue }
                let t = v.uprightTransform
                    .concatenating(fit(v.uprightSize, into: projectUpright))
                    .concatenating(toStored)
                li.setTransform(t, at: clip.start.cmTime)
            }
            return li
        }
        vc.instructions = [instruction]
        return BuiltComposition(composition: comp, videoComposition: vc)
    }

    private static func insert(_ range: CMTimeRange, of source: AVAssetTrack, into track: AVMutableCompositionTrack, at start: Double) -> Bool {
        let end = track.segments.last.map { $0.timeMapping.target.end } ?? .zero
        var at = start.cmTime
        if at > end {
            track.insertEmptyTimeRange(CMTimeRange(start: end, end: at))
        } else if at < end {
            // Rounding can make neighbours overlap by a tick; never insert into the middle.
            at = end
        }
        // A source track can be slightly shorter than the container; clamp to it.
        var r = range
        let srcEnd = source.timeRange.end
        if r.end > srcEnd { r = CMTimeRange(start: r.start, end: srcEnd) }
        guard r.duration > .zero else { return false }
        do {
            try track.insertTimeRange(r, of: source, at: at)
            return true
        } catch {
            NSLog("SilenceCut: insert failed: \(error)")
            return false
        }
    }

    /// Aspect-fit (letterbox) a size into another one.
    static func fit(_ a: CGSize, into b: CGSize) -> CGAffineTransform {
        guard a.width > 0, a.height > 0 else { return .identity }
        let s = min(b.width / a.width, b.height / a.height)
        let tx = (b.width - a.width * s) / 2
        let ty = (b.height - a.height * s) / 2
        return CGAffineTransform(scaleX: s, y: s).concatenating(CGAffineTransform(translationX: tx, y: ty))
    }
}
