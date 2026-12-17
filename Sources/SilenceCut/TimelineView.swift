import AppKit
import SwiftUI

final class BlockMenuItem: NSMenuItem {
    private let block: () -> Void
    init(_ title: String, key: String = "", enabled: Bool = true, _ block: @escaping () -> Void) {
        self.block = block
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = []
        target = self
        isEnabled = enabled
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { block() }
}

final class TimelineNSView: NSView, NSMenuDelegate {
    weak var model: EditorModel?

    let rulerH: CGFloat = 28
    let headerW: CGFloat = 140
    let rowH: CGFloat = 108
    let audioH: CGFloat = 38

    private enum Drag {
        case none
        case scrub
        case move(anchor: UUID, start: NSPoint, items: [(clip: Clip, row: Int)])
        case trim(id: UUID, left: Bool, snapshot: [Layer])
    }
    private var drag: Drag = .none
    private var didMove = false
    private var moveDT: Double = 0
    private var moveDRow = 0
    private var snapTime: Double?
    private var highlightedGap: (row: Int, start: Double, end: Double)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: UserDefaults.didChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func settingsChanged() { DispatchQueue.main.async { self.needsDisplay = true } }
    @objc func scrolled() { needsDisplay = true }
    @objc func containerResized() { refresh() }

    // MARK: Geometry

    private var pps: Double { model?.pps ?? 60 }
    private var layers: [Layer] { model?.layers ?? [] }
    func x(for t: Double) -> CGFloat { headerW + CGFloat(t * pps) }
    func time(for x: CGFloat) -> Double { max(0, Double(x - headerW) / pps) }
    func rowY(_ i: Int) -> CGFloat { rulerH + CGFloat(i) * rowH }
    func row(at y: CGFloat) -> Int { Int(floor((y - rulerH) / rowH)) }

    func clipRect(_ c: Clip, row: Int) -> NSRect {
        NSRect(x: x(for: c.start), y: rowY(row) + 4, width: max(3, CGFloat(c.duration * pps)), height: rowH - 8)
    }

    private func hitClip(_ p: NSPoint) -> (row: Int, clip: Clip)? {
        let r = row(at: p.y)
        guard r >= 0, r < layers.count else { return nil }
        guard let c = layers[r].clips.first(where: { clipRect($0, row: r).contains(p) }) else { return nil }
        return (r, c)
    }

    func refresh() {
        guard let model, let sv = enclosingScrollView else { return }
        let w = max(sv.contentSize.width, headerW + CGFloat((model.duration + 30) * pps))
        let h = max(sv.contentSize.height, rulerH + CGFloat(model.layers.count + 1) * rowH)
        if frame.size != NSSize(width: w, height: h) { setFrameSize(NSSize(width: w, height: h)) }
        if model.isPlaying {
            let px = x(for: model.playhead)
            let vis = visibleRect
            if px > vis.maxX - 30 || px < vis.minX + headerW {
                scroll(NSPoint(x: max(0, px - headerW - 40), y: vis.minY))
            }
        }
        needsDisplay = true
    }

    func zoom(by factor: Double, anchorX: CGFloat?) {
        guard let model else { return }
        let vis = visibleRect
        let ax = anchorX ?? (model.playhead > 0 ? x(for: model.playhead) : vis.minX + headerW)
        let t = time(for: ax)
        let offset = ax - vis.minX
        model.pps = min(1000, max(0.2, model.pps * factor))
        refresh()
        scroll(NSPoint(x: max(0, x(for: t) - offset), y: visibleRect.minY))
    }

    func zoomToFit() {
        guard let model, let sv = enclosingScrollView, model.duration > 0 else { return }
        model.pps = min(1000, max(0.2, Double(sv.contentSize.width - headerW - 40) / model.duration))
        refresh()
        scroll(NSPoint(x: 0, y: visibleRect.minY))
    }

    // MARK: Drawing

    private let rowColors = [NSColor(white: 0.145, alpha: 1), NSColor(white: 0.13, alpha: 1)]

    override func draw(_ dirty: NSRect) {
        guard let model else { return }
        let vis = visibleRect
        NSColor(white: 0.11, alpha: 1).setFill()
        dirty.fill()

        let settings = SilenceSettings.current
        let movingIDs: Set<UUID>
        if case .move(_, _, let items) = drag, didMove { movingIDs = Set(items.map(\.clip.id)) } else { movingIDs = [] }

        for (i, layer) in layers.enumerated() {
            let rowRect = NSRect(x: dirty.minX, y: rowY(i), width: dirty.width, height: rowH)
            guard rowRect.intersects(dirty) else { continue }
            rowColors[i % 2].setFill()
            rowRect.fill()
            NSColor(white: 0.2, alpha: 1).setFill()
            NSRect(x: dirty.minX, y: rowRect.maxY - 1, width: dirty.width, height: 1).fill()
            for c in layer.clips {
                let r = clipRect(c, row: i)
                guard r.intersects(dirty) else { continue }
                drawClip(c, in: r, layer: layer, dirty: dirty, settings: settings,
                         selected: model.selection.contains(c.id), alpha: movingIDs.contains(c.id) ? 0.3 : 1)
            }
        }

        // "New layer" drop row hint while dragging.
        if case .move(_, _, let items) = drag, didMove {
            if items.contains(where: { $0.row + moveDRow >= layers.count }) {
                let r = NSRect(x: vis.minX + headerW, y: rowY(layers.count), width: vis.width - headerW, height: rowH)
                NSColor.systemBlue.withAlphaComponent(0.12).setFill()
                r.fill()
                text("New layer", at: NSPoint(x: r.minX + 12, y: r.minY + 8), size: 12, color: .secondaryLabelColor)
            }
            for (clip, row) in items {
                var c = clip
                c.start += moveDT
                let target = min(row + moveDRow, layers.count)
                drawClip(c, in: clipRect(c, row: target), layer: layers[min(row, layers.count - 1)], dirty: dirty,
                         settings: settings, selected: true, alpha: 0.85)
            }
        }

        if let g = highlightedGap {
            let r = NSRect(x: x(for: g.start), y: rowY(g.row) + 4, width: CGFloat((g.end - g.start) * pps), height: rowH - 8)
            NSColor.systemBlue.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
            NSColor.systemBlue.setStroke()
            let border = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
            border.setLineDash([5, 4], count: 2, phase: 0)
            border.lineWidth = 1.5
            border.stroke()
        }

        if let s = snapTime {
            NSColor.systemYellow.setFill()
            NSRect(x: x(for: s) - 0.5, y: vis.minY + rulerH, width: 1, height: vis.height).fill()
        }

        if layers.isEmpty || model.allClips.isEmpty {
            let msg = "Import a video (⌘I) or drop video files here"
            text(msg, at: NSPoint(x: vis.minX + headerW + 24, y: vis.minY + rulerH + 40), size: 15, color: .secondaryLabelColor)
        }

        // Playhead line
        let px = x(for: model.playhead)
        NSColor.systemRed.setFill()
        NSRect(x: px - 0.75, y: vis.minY, width: 1.5, height: vis.height).fill()

        drawHeaders(vis: vis)
        drawRuler(vis: vis)

        // Playhead handle on top of the ruler
        if px >= vis.minX + headerW {
            let handle = NSBezierPath()
            handle.move(to: NSPoint(x: px - 7, y: vis.minY + 2))
            handle.line(to: NSPoint(x: px + 7, y: vis.minY + 2))
            handle.line(to: NSPoint(x: px + 7, y: vis.minY + rulerH - 10))
            handle.line(to: NSPoint(x: px, y: vis.minY + rulerH))
            handle.line(to: NSPoint(x: px - 7, y: vis.minY + rulerH - 10))
            handle.close()
            NSColor.systemRed.setFill()
            handle.fill()
        }

        // Corner
        NSColor(white: 0.17, alpha: 1).setFill()
        let corner = NSRect(x: vis.minX, y: vis.minY, width: headerW, height: rulerH)
        corner.fill()
        text(model.timecode(model.playhead), at: NSPoint(x: corner.minX + 10, y: corner.minY + 7), size: 11,
             color: .white, mono: true)
    }

    private func drawClip(_ c: Clip, in r: NSRect, layer: Layer, dirty: NSRect, settings: SilenceSettings,
                          selected: Bool, alpha: CGFloat) {
        guard let m = model?.media[c.mediaID] else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setAlpha(alpha)
        NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).addClip()

        let vRect = NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height - audioH)
        let aRect = NSRect(x: r.minX, y: vRect.maxY, width: r.width, height: audioH)

        // Video strip
        NSColor(srgbRed: 0.2, green: 0.3, blue: 0.5, alpha: 1).setFill()
        vRect.fill()
        if m.video != nil, !m.thumbnails.isEmpty {
            let aspect = m.displaySize.width / max(1, m.displaySize.height)
            let tw = max(24, vRect.height * aspect)
            var sx = r.minX
            if dirty.minX > sx { sx += floor((dirty.minX - sx) / tw) * tw }
            let limit = min(r.maxX, dirty.maxX)
            while sx < limit {
                let t = c.sourceStart + Double(sx - r.minX + tw / 2) / pps
                if let img = m.thumbnail(at: min(t, c.sourceEnd)) {
                    img.draw(in: NSRect(x: sx, y: vRect.minY, width: tw, height: vRect.height), from: .zero,
                             operation: .sourceOver, fraction: layer.hidden ? 0.3 : 1, respectFlipped: true, hints: nil)
                }
                sx += tw
            }
        } else if m.video == nil {
            text("♪ audio", at: NSPoint(x: vRect.minX + 8, y: vRect.midY - 6), size: 11, color: .white)
        }

        // Audio bar
        NSColor(srgbRed: 0.06, green: 0.13, blue: 0.1, alpha: 1).setFill()
        aRect.fill()
        NSColor(white: 0, alpha: 0.6).setFill()
        NSRect(x: aRect.minX, y: aRect.minY, width: aRect.width, height: 1).fill()
        if !m.envelope.isEmpty {
            let loud = NSBezierPath(), quiet = NSBezierPath()
            let step: CGFloat = 2
            var px = max(aRect.minX, dirty.minX - step)
            px = aRect.minX + floor((px - aRect.minX) / step) * step
            let endX = min(aRect.maxX, dirty.maxX + step)
            let maxH = aRect.height - 6
            let thresholdNorm = CGFloat(min(1, max(0, (settings.thresholdDB + 60) / 60)))
            while px < endX {
                let t0 = c.sourceStart + Double(px - aRect.minX) / pps
                let pk = m.peak(from: t0, to: t0 + Double(step) / pps)
                let db = 20 * log10(Double(max(pk, 1e-6)))
                let norm = CGFloat(min(1, max(0, (db + 60) / 60)))
                let h = max(1, norm * maxH)
                let bar = NSRect(x: px, y: aRect.midY - h / 2, width: max(1, step - 0.6), height: h)
                (db >= settings.thresholdDB ? loud : quiet).appendRect(bar)
                px += step
            }
            NSColor(srgbRed: 0.3, green: 0.85, blue: 0.5, alpha: layer.muted ? 0.3 : 1).setFill()
            loud.fill()
            NSColor(white: 0.45, alpha: layer.muted ? 0.3 : 0.8).setFill()
            quiet.fill()
            // Threshold guides
            NSColor.systemOrange.withAlphaComponent(0.35).setFill()
            let th = thresholdNorm * maxH / 2
            NSRect(x: aRect.minX, y: aRect.midY - th, width: aRect.width, height: 0.5).fill()
            NSRect(x: aRect.minX, y: aRect.midY + th, width: aRect.width, height: 0.5).fill()
        } else {
            let label = m.audio == nil ? "No audio" : (m.audioAnalyzed ? "Silent" : "Analysing audio…")
            text(label, at: NSPoint(x: aRect.minX + 8, y: aRect.midY - 7), size: 10, color: .secondaryLabelColor)
        }
        if layer.muted {
            text("Muted", at: NSPoint(x: aRect.minX + 8, y: aRect.minY + 2), size: 9, color: .systemOrange)
        }

        // Name tag
        if r.width > 40 {
            let name = m.name as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white]
            let size = name.size(withAttributes: attrs)
            let tagX = max(r.minX, min(visibleRect.minX + headerW, r.maxX - size.width - 10))
            let tag = NSRect(x: tagX + 3, y: r.minY + 3, width: min(size.width + 8, r.width - 6), height: size.height + 2)
            NSColor(white: 0, alpha: 0.55).setFill()
            NSBezierPath(roundedRect: tag, xRadius: 3, yRadius: 3).fill()
            name.draw(with: tag.insetBy(dx: 4, dy: 1), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()

        let border = NSBezierPath(roundedRect: r.insetBy(dx: selected ? 1 : 0.5, dy: selected ? 1 : 0.5), xRadius: 5, yRadius: 5)
        border.lineWidth = selected ? 2 : 1
        (selected ? NSColor.systemYellow : NSColor(white: 0.45, alpha: 1)).withAlphaComponent(alpha).setStroke()
        border.stroke()
    }

    private func headerIconRects(row i: Int, vis: NSRect) -> (eye: NSRect, speaker: NSRect) {
        let y = rowY(i) + rowH - 30
        return (NSRect(x: vis.minX + 10, y: y, width: 22, height: 20), NSRect(x: vis.minX + 38, y: y, width: 22, height: 20))
    }

    private func drawHeaders(vis: NSRect) {
        let colRect = NSRect(x: vis.minX, y: vis.minY, width: headerW, height: vis.height)
        NSColor(white: 0.165, alpha: 1).setFill()
        colRect.fill()
        for (i, layer) in layers.enumerated() {
            let r = NSRect(x: vis.minX, y: rowY(i), width: headerW, height: rowH)
            guard r.intersects(vis) else { continue }
            if layer.id == model?.activeLayer?.id {
                NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
                r.fill()
                NSColor.controlAccentColor.setFill()
                NSRect(x: r.minX, y: r.minY, width: 3, height: r.height).fill()
            }
            NSColor(white: 0.24, alpha: 1).setFill()
            NSRect(x: r.minX, y: r.maxY - 1, width: r.width, height: 1).fill()
            text(layer.name, at: NSPoint(x: r.minX + 10, y: r.minY + 10), size: 12, color: .white, weight: .semibold)
            let n = layer.clips.count
            text("\(n) clip\(n == 1 ? "" : "s")", at: NSPoint(x: r.minX + 10, y: r.minY + 28), size: 10, color: .secondaryLabelColor)
            if i == 0, layers.count > 1 {
                text("top", at: NSPoint(x: r.minX + 10, y: r.minY + 42), size: 9, color: .tertiaryLabelColor)
            }
            let icons = headerIconRects(row: i, vis: vis)
            symbol(layer.hidden ? "eye.slash" : "eye", in: icons.eye, color: layer.hidden ? .systemOrange : .white)
            symbol(layer.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", in: icons.speaker,
                   color: layer.muted ? .systemOrange : .white)
        }
        NSColor(white: 0.3, alpha: 1).setFill()
        NSRect(x: vis.minX + headerW - 1, y: vis.minY, width: 1, height: vis.height).fill()
    }

    private func drawRuler(vis: NSRect) {
        let r = NSRect(x: vis.minX + headerW, y: vis.minY, width: vis.width - headerW, height: rulerH)
        NSColor(white: 0.19, alpha: 1).setFill()
        r.fill()
        NSColor(white: 0.32, alpha: 1).setFill()
        NSRect(x: vis.minX, y: r.maxY - 1, width: vis.width, height: 1).fill()

        let steps: [Double] = [0.04, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let major = steps.first { $0 * pps >= 80 } ?? 7200
        let minor = major / 5
        let t0 = time(for: r.minX), t1 = time(for: r.maxX)
        var k = Int(floor(t0 / minor))
        let kEnd = Int(ceil(t1 / minor))
        NSColor(white: 0.55, alpha: 1).setFill()
        while k <= kEnd {
            let t = Double(k) * minor
            let px = x(for: t)
            if px >= r.minX {
                let isMajor = k % 5 == 0
                NSRect(x: px, y: r.maxY - (isMajor ? 12 : 5), width: 1, height: isMajor ? 12 : 5).fill()
                if isMajor {
                    text(rulerLabel(t, step: major), at: NSPoint(x: px + 4, y: r.minY + 3), size: 10, color: .secondaryLabelColor, mono: true)
                }
            }
            k += 1
        }
    }

    private func rulerLabel(_ t: Double, step: Double) -> String {
        let total = Int(t)
        let h = total / 3600, m = (total / 60) % 60, s = total % 60
        var base = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        if step < 1 { base += String(format: ".%02d", Int(((t - Double(total)) * 100).rounded())) }
        return base
    }

    private func text(_ s: String, at p: NSPoint, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular, mono: Bool = false) {
        let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        (s as NSString).draw(at: p, withAttributes: [.font: font, .foregroundColor: color])
    }

    private func symbol(_ name: String, in r: NSRect, color: NSColor) {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium).applying(.init(paletteColors: [color]))) else { return }
        let s = img.size
        img.draw(in: NSRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
    }

    private func edgeHit(_ p: NSPoint) -> (clip: Clip, left: Bool)? {
        guard p.x > visibleRect.minX + headerW, let (row, c) = hitClip(p) else { return nil }
        let r = clipRect(c, row: row)
        let zone = min(8, r.width / 4)
        if p.x - r.minX <= zone { return (c, true) }
        if r.maxX - p.x <= zone { return (c, false) }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        (edgeHit(p) != nil ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let model else { return }
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let vis = visibleRect
        didMove = false
        moveDT = 0
        moveDRow = 0
        snapTime = nil

        if p.y < vis.minY + rulerH {
            drag = .scrub
            model.pause()
            model.seek(to: time(for: max(p.x, vis.minX + headerW)))
            return
        }
        if p.x < vis.minX + headerW {
            drag = .none
            let r = row(at: p.y)
            guard r >= 0, r < layers.count else { return }
            model.selectedLayerID = layers[r].id
            let icons = headerIconRects(row: r, vis: vis)
            if icons.eye.contains(p) { model.toggleHidden(layers[r].id) }
            else if icons.speaker.contains(p) { model.toggleMute(layers[r].id) }
            else { model.selection = Set(layers[r].clips.map(\.id)) }
            return
        }
        if let rowHit = hitClip(p) { model.selectedLayerID = layers[rowHit.row].id }
        if let (c, left) = edgeHit(p) {
            model.selection = [c.id]
            drag = .trim(id: c.id, left: left, snapshot: model.layers)
            return
        }
        if let (_, c) = hitClip(p) {
            let toggle = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
            if toggle {
                if model.selection.contains(c.id) { model.selection.remove(c.id) } else { model.selection.insert(c.id) }
            } else if !model.selection.contains(c.id) {
                model.selection = [c.id]
            }
            guard model.selection.contains(c.id) else { drag = .none; return }
            var items: [(clip: Clip, row: Int)] = []
            for (i, l) in layers.enumerated() {
                for clip in l.clips where model.selection.contains(clip.id) { items.append((clip, i)) }
            }
            drag = .move(anchor: c.id, start: p, items: items)
            return
        }
        // Empty area: clear selection, pick that layer and move the playhead.
        model.selection = []
        let emptyRow = row(at: p.y)
        model.selectedLayerID = emptyRow >= 0 && emptyRow < layers.count ? layers[emptyRow].id : nil
        drag = .scrub
        model.pause()
        model.seek(to: time(for: p.x))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model else { return }
        let p = convert(event.locationInWindow, from: nil)
        switch drag {
        case .none:
            return
        case .scrub:
            model.seek(to: time(for: max(p.x, visibleRect.minX + headerW)))
        case .trim(let id, let left, _):
            var t = model.snapToFrame(time(for: p.x))
            if let s = snap(t, excluding: [id]) { t = s; snapTime = s } else { snapTime = nil }
            model.trimLive(id: id, leftEdge: left, to: t)
        case .move(let anchor, let start, let items):
            let dx = p.x - start.x, dy = p.y - start.y
            if !didMove && hypot(dx, dy) < 4 { return }
            didMove = true
            var dt = Double(dx) / pps
            let minStart = items.map(\.clip.start).min() ?? 0
            dt = max(dt, -minStart)
            guard let a = items.first(where: { $0.clip.id == anchor })?.clip else { return }
            let excluded = Set(items.map(\.clip.id))
            snapTime = nil
            if let s = snap(a.start + dt, excluding: excluded) {
                dt = s - a.start
                snapTime = s
            } else if let s = snap(a.end + dt, excluding: excluded) {
                dt = s - a.end
                snapTime = s
            } else {
                dt = model.snapToFrame(a.start + dt) - a.start
            }
            moveDT = max(dt, -minStart)
            let minRow = items.map(\.row).min() ?? 0
            let maxRow = items.map(\.row).max() ?? 0
            moveDRow = min(max(Int((dy / rowH).rounded()), -minRow), layers.count - maxRow)
            autoscroll(with: event)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let model else { return }
        switch drag {
        case .move(let anchor, _, let items):
            if didMove {
                model.moveClips(items.map { ($0.clip.id, $0.row + moveDRow, $0.clip.start + moveDT) })
            } else if !event.modifierFlags.contains(.shift) && !event.modifierFlags.contains(.command) {
                model.selection = [anchor]
            }
        case .trim(_, _, let snapshot):
            if snapshot != model.layers { model.pushUndo(snapshot) }
        default:
            break
        }
        drag = .none
        didMove = false
        snapTime = nil
        needsDisplay = true
    }

    /// Snaps a time to clip edges or the playhead when within 8 pt.
    private func snap(_ t: Double, excluding: Set<UUID>) -> Double? {
        guard let model else { return nil }
        var candidates = [0, model.playhead]
        for c in model.allClips where !excluding.contains(c.id) { candidates += [c.start, c.end] }
        let limit = 8 / pps
        return candidates.filter { abs($0 - t) < limit }.min { abs($0 - t) < abs($1 - t) }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, anchorX: convert(event.locationInWindow, from: nil).x)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command) {
            let d = event.scrollingDeltaY
            guard d != 0 else { return }
            zoom(by: d > 0 ? 1.08 : 1 / 1.08, anchorX: convert(event.locationInWindow, from: nil).x)
        } else {
            super.scrollWheel(with: event)
        }
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let r = row(at: p.y)

        if p.x < visibleRect.minX + headerW, r >= 0, r < layers.count {
            let layer = layers[r]
            menu.addItem(BlockMenuItem("Remove Silent Parts in “\(layer.name)”", enabled: !layer.clips.isEmpty) { model.removeSilence(inLayer: layer.id) })
            menu.addItem(.separator())
            menu.addItem(BlockMenuItem(layer.muted ? "Unmute Audio" : "Mute Audio") { model.toggleMute(layer.id) })
            menu.addItem(BlockMenuItem(layer.hidden ? "Show Video" : "Hide Video") { model.toggleHidden(layer.id) })
            menu.addItem(.separator())
            menu.addItem(BlockMenuItem("Add Layer Above") { model.addLayer(at: r) })
            menu.addItem(BlockMenuItem("Add Layer Below") { model.addLayer(at: r + 1) })
            menu.addItem(BlockMenuItem("Delete Layer") { model.deleteLayer(layer.id) })
            return menu
        }
        if let (_, c) = hitClip(p) {
            if !model.selection.contains(c.id) { model.selection = [c.id] }
            let n = model.selection.count
            let suffix = n > 1 ? " (\(n) clips)" : ""
            let canSplit = model.allClips.contains { model.selection.contains($0.id) && model.playhead > $0.start && model.playhead < $0.end }
            menu.addItem(BlockMenuItem("Remove Silent Parts" + suffix) { model.removeSilence(clipIDs: model.selection) })
            menu.addItem(.separator())
            menu.addItem(BlockMenuItem("Split at Playhead", key: "s", enabled: canSplit) { model.splitAtPlayhead() })
            menu.addItem(BlockMenuItem("Delete" + suffix, key: "\u{8}") { model.deleteSelected(ripple: false) })
            menu.addItem(BlockMenuItem("Ripple Delete" + suffix) { model.deleteSelected(ripple: true) })
            return menu
        }
        if r >= 0, r < layers.count {
            let layer = layers[r]
            let t = time(for: p.x)
            if let g = model.gap(inLayer: layer.id, at: t) {
                highlightedGap = (r, g.start, g.end)
                needsDisplay = true
                let title = String(format: "Close Gap (move the rest left %.2f s)", g.end - g.start)
                menu.addItem(BlockMenuItem(title) { model.closeGap(inLayer: layer.id, at: t) })
            }
            menu.addItem(BlockMenuItem("Close All Gaps in “\(layer.name)”", enabled: model.hasGaps(inLayer: layer.id)) {
                model.closeAllGaps(inLayer: layer.id)
            })
            menu.addItem(.separator())
            menu.addItem(BlockMenuItem("Remove Silent Parts in “\(layer.name)”", enabled: !layer.clips.isEmpty) { model.removeSilence(inLayer: layer.id) })
            menu.addItem(.separator())
            menu.delegate = self
        }
        menu.addItem(BlockMenuItem("Import Video…") { model.showImportPanel() })
        menu.addItem(BlockMenuItem("Add Layer") { model.addLayer(at: 0) })
        return menu
    }

    func menuDidClose(_ menu: NSMenu) {
        highlightedGap = nil
        needsDisplay = true
    }

    // MARK: Drag & drop files

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let model,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        let p = convert(sender.draggingLocation, from: nil)
        let r = row(at: p.y)
        model.importMedia(urls: urls, at: model.allClips.isEmpty ? 0 : time(for: p.x), layerIndex: r >= 0 && r < layers.count ? r : nil)
        return true
    }
}

// MARK: - SwiftUI bridge

struct TimelineRepresentable: NSViewRepresentable {
    let model: EditorModel
    // Passed in so SwiftUI redraws the timeline when they change.
    let layers: [Layer]
    let playhead: Double
    let selection: Set<UUID>
    let selectedLayer: UUID?
    let pps: Double
    let revision: Int
    let isPlaying: Bool

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSScrollView()
        sv.hasHorizontalScroller = true
        sv.hasVerticalScroller = true
        sv.drawsBackground = true
        sv.backgroundColor = NSColor(white: 0.11, alpha: 1)
        let tv = TimelineNSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 400))
        tv.model = model
        model.timelineView = tv
        sv.documentView = tv
        sv.contentView.postsBoundsChangedNotifications = true
        sv.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(tv, selector: #selector(TimelineNSView.scrolled), name: NSView.boundsDidChangeNotification, object: sv.contentView)
        NotificationCenter.default.addObserver(tv, selector: #selector(TimelineNSView.containerResized), name: NSView.frameDidChangeNotification, object: sv.contentView)
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        (sv.documentView as? TimelineNSView)?.refresh()
    }
}
