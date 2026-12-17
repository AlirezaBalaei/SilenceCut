import Foundation

/// Pure timeline edits used by the command-line tool. They mirror what the editor does
/// (EditorModel), but work on plain values so they can run without the UI.
enum TimelineOps {
    /// One layer with the files placed back to back from time 0 (like importing them into an empty editor).
    static func sequence(_ items: [MediaItem]) -> [Layer] {
        var t = 0.0
        var clips: [Clip] = []
        for m in items {
            clips.append(Clip(mediaID: m.id, sourceStart: 0, duration: m.duration, start: t))
            t += m.duration
        }
        return [Layer(name: "Layer 1", clips: clips)]
    }

    static func duration(_ layers: [Layer]) -> Double {
        layers.flatMap(\.clips).map(\.end).max() ?? 0
    }

    /// Splits every clip that contains `t` (more than half a frame from either edge).
    static func split(_ layers: [Layer], at t: Double, frame: Double) -> [Layer] {
        layers.map { layer in
            var l = layer
            l.clips = layer.clips.flatMap { c -> [Clip] in
                guard t > c.start + frame / 2, t < c.end - frame / 2 else { return [c] }
                let offset = t - c.start
                var a = c
                a.duration = offset
                var b = c
                b.id = UUID()
                b.start = t
                b.sourceStart = c.sourceStart + offset
                b.duration = c.duration - offset
                return [a, b]
            }
            return l
        }
    }

    /// Merges overlapping/touching ranges and drops empty ones.
    static func normalize(_ ranges: [(Double, Double)]) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        for r in ranges.filter({ $0.1 > $0.0 }).sorted(by: { $0.0 < $1.0 }) {
            if let last = out.last, r.0 <= last.1 + 1e-6 {
                out[out.count - 1].1 = max(last.1, r.1)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// The parts of [0, total] not covered by `ranges`.
    static func complement(_ ranges: [(Double, Double)], total: Double) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        var t = 0.0
        for r in normalize(ranges) {
            if r.0 > t { out.append((t, min(r.0, total))) }
            t = max(t, r.1)
        }
        if t < total { out.append((t, total)) }
        return out.filter { $0.1 - $0.0 > 1e-6 }
    }

    /// Deletes everything inside `ranges` (timeline time) from every layer. With `closeGaps`,
    /// later clips move left by the removed length, keeping all layers in sync.
    static func removeRanges(_ layers: [Layer], _ ranges: [(Double, Double)], closeGaps: Bool, frame: Double) -> [Layer] {
        let rs = normalize(ranges.map { (snap($0.0, frame), snap($0.1, frame)) })
        guard !rs.isEmpty else { return layers }
        var ls = layers
        for r in rs {
            ls = split(ls, at: r.0, frame: frame)
            ls = split(ls, at: r.1, frame: frame)
        }
        func removedBefore(_ t: Double) -> Double {
            rs.reduce(0) { $0 + max(0, min($1.1, t) - $1.0) }
        }
        return ls.map { layer in
            var l = layer
            l.clips = layer.clips.compactMap { c in
                let mid = c.start + c.duration / 2
                if rs.contains(where: { mid > $0.0 && mid < $0.1 }) { return nil }
                var k = c
                if closeGaps { k.start -= removedBefore(c.start) }
                return k
            }
            return l
        }
    }

    struct SilenceResult {
        var layers: [Layer]
        var cuts = 0
        var removed = 0.0
    }

    /// Removes the silent parts of every clip (optionally only clips on the given layers and
    /// inside `within`), exactly like "Remove Silent Parts" in the editor.
    static func removeSilence(_ layers: [Layer], media: [UUID: MediaItem], settings: SilenceSettings, frame: Double,
                              within: (Double, Double)? = nil, onlyLayers: Set<Int>? = nil) -> SilenceResult {
        var ls = layers
        if let w = within {
            ls = split(ls, at: snap(w.0, frame), frame: frame)
            ls = split(ls, at: snap(w.1, frame), frame: frame)
        }
        var result = SilenceResult(layers: ls)
        for li in ls.indices {
            if let only = onlyLayers, !only.contains(li) { continue }
            var shift = 0.0
            var out: [Clip] = []
            for original in ls[li].clips.sorted(by: { $0.start < $1.start }) {
                var c = original
                c.start -= shift
                let mid = original.start + original.duration / 2
                let inside = within.map { mid > $0.0 && mid < $0.1 } ?? true
                guard inside, let m = media[c.mediaID], m.audio != nil, !m.envelope.isEmpty else {
                    out.append(c)
                    continue
                }
                let keeps = SilenceDetector.keepRanges(envelope: m.envelope, rate: m.envelopeRate,
                                                       from: c.sourceStart, to: c.sourceEnd,
                                                       settings: settings, frame: frame)
                let kept = keeps.reduce(0) { $0 + $1.1 - $1.0 }
                let removed = c.duration - kept
                guard removed > frame / 2 else {
                    out.append(c)
                    continue
                }
                var cursor = c.start
                for (i, k) in keeps.enumerated() {
                    var p = c
                    if i > 0 { p.id = UUID() }
                    p.sourceStart = k.0
                    p.duration = k.1 - k.0
                    p.start = settings.closeGaps ? cursor : c.start + (k.0 - c.sourceStart)
                    cursor += p.duration
                    out.append(p)
                }
                if let first = keeps.first, let last = keeps.last {
                    result.cuts += keeps.count - 1
                    if first.0 > c.sourceStart + 1e-3 { result.cuts += 1 }
                    if last.1 < c.sourceEnd - 1e-3 { result.cuts += 1 }
                } else {
                    result.cuts += 1
                }
                result.removed += removed
                if settings.closeGaps { shift += removed }
            }
            ls[li].clips = out
        }
        result.layers = ls
        return result
    }

    /// Pushes every clip on the layer together, starting at 0 ("Close All Gaps").
    static func closeAllGaps(_ layer: Layer) -> Layer {
        var l = layer
        var t = 0.0
        l.clips = layer.clips.sorted { $0.start < $1.start }.map { c in
            var k = c
            k.start = t
            t += c.duration
            return k
        }
        return l
    }

    static func snap(_ t: Double, _ frame: Double) -> Double {
        guard frame > 0 else { return t }
        return (t / frame).rounded() * frame
    }
}
