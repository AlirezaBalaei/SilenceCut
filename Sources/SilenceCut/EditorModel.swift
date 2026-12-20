import AppKit
import AVFoundation
import Observation
import UniformTypeIdentifiers

struct ExportState: Identifiable {
    let id = UUID()
    let url: URL
    var progress: Double = 0
    var finished = false
    var error: String?
}

@MainActor
@Observable
final class EditorModel {
    static let shared = EditorModel()
    var dropTargeted = false
    var layers: [Layer] = []
    var media: [UUID: MediaItem] = [:]
    var mediaOrder: [UUID] = []
    var selection: Set<UUID> = []
    /// The layer picked by clicking its name, a clip on it, or its empty space.
    var selectedLayerID: UUID?
    var playhead: Double = 0
    var isPlaying = false
    var pps: Double = 60                // timeline zoom: points per second
    var revision = 0                    // bumped when thumbnails / waveforms arrive
    var statusMessage = ""
    var exportState: ExportState?
    private(set) var undoStack: [[Layer]] = []
    private(set) var redoStack: [[Layer]] = []

    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored weak var timelineView: TimelineNSView?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: Any?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var rebuildTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var pendingSeek: CMTime?
    @ObservationIgnored private var exporter: Exporter?
    @ObservationIgnored var analysisTasks: [UUID: Task<Void, Never>] = [:]

    init() {
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying, !self.isSeeking else { return }
                self.playhead = t.seconds
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.isPlaying = false
                self.playhead = self.duration
            }
        }
    }

    // MARK: Derived

    var duration: Double { layers.flatMap(\.clips).map(\.end).max() ?? 0 }
    var allClips: [Clip] { layers.flatMap(\.clips) }

    /// The file whose settings the export reproduces: the first imported video.
    var projectMedia: MediaItem? {
        let items = mediaOrder.compactMap { media[$0] }
        return items.first { $0.video != nil } ?? items.first
    }

    var frameDuration: Double { projectMedia?.video?.frameDuration.seconds ?? 1.0 / 30 }
    var fps: Double { 1 / frameDuration }
    func snapToFrame(_ t: Double) -> Double { max(0, (t / frameDuration).rounded() * frameDuration) }

    func timecode(_ t: Double) -> String {
        let f = Int((max(0, t) * fps).rounded())
        let r = max(1, Int(fps.rounded()))
        let frames = f % r, secs = (f / r) % 60, mins = (f / r / 60) % 60, hours = f / r / 3600
        return String(format: "%02d:%02d:%02d:%02d", hours, mins, secs, frames)
    }

    func layerIndex(ofClip id: UUID) -> Int? { layers.firstIndex { $0.clips.contains { $0.id == id } } }
    func clip(_ id: UUID) -> Clip? { allClips.first { $0.id == id } }

    // MARK: Undo

    /// Applies an edit as one undoable step.
    func commit(_ change: (inout [Layer]) -> Void) {
        let before = layers
        var after = layers
        change(&after)
        guard after != before else { return }
        pushUndo(before)
        layers = after
        let ids = Set(after.flatMap(\.clips).map(\.id))
        selection = selection.intersection(ids)
        timelineDidChange()
    }

    /// Records a snapshot taken before a live (drag) edit.
    func pushUndo(_ snapshot: [Layer]) {
        undoStack.append(snapshot)
        if undoStack.count > 300 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(layers)
        layers = prev
        timelineDidChange()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(layers)
        layers = next
        timelineDidChange()
    }

    func setStatus(_ s: String) {
        statusMessage = s
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.statusMessage = "" }
        }
    }

    // MARK: Import

    func showImportPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.movie, .audiovisualContent, .audio]
        panel.message = "Choose video files to import"
        guard panel.runModal() == .OK else { return }
        importMedia(urls: panel.urls)
    }

    func importMedia(urls: [URL], at time: Double? = nil, layerIndex: Int? = nil) {
        Task { await importMediaAsync(urls: urls, at: time, layerIndex: layerIndex) }
    }

    func importMediaAsync(urls: [URL], at time: Double? = nil, layerIndex: Int? = nil) async {
        var loaded: [MediaItem] = []
        for url in urls {
            do {
                let item = try await MediaItem.load(url: url) { message in
                    Task { @MainActor in self.setStatus(message) }
                }
                media[item.id] = item
                mediaOrder.append(item.id)
                loaded.append(item)
                startAnalysis(item)
            } catch {
                setStatus("Could not open \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        guard !loaded.isEmpty else { return }
        let wasEmpty = allClips.isEmpty
        commit { layers in
            var target: Int
            if let li = layerIndex, li < layers.count {
                target = li
            } else if wasEmpty, !layers.isEmpty {
                target = layers.count - 1
            } else {
                layers.insert(Layer(name: nextLayerName(layers)), at: 0)
                target = 0
            }
            var t = time.map(snapToFrame) ?? (wasEmpty ? 0 : snapToFrame(playhead))
            for item in loaded {
                var c = Clip(mediaID: item.id, sourceStart: 0, duration: item.duration, start: t)
                c.start = Self.freeStart(for: c, in: layers[target].clips, desired: t)
                layers[target].clips.append(c)
                t = c.end
            }
        }
        if wasEmpty {
            DispatchQueue.main.async { self.timelineView?.zoomToFit() }
        }
        setStatus("Imported \(loaded.map(\.name).joined(separator: ", "))")
    }

    private func nextLayerName(_ layers: [Layer]) -> String {
        var n = layers.count + 1
        while layers.contains(where: { $0.name == "Layer \(n)" }) { n += 1 }
        return "Layer \(n)"
    }

    func startAnalysis(_ item: MediaItem) {
        let id = item.id
        analysisTasks[id] = Task { [weak self] in
            async let wave: Void = self?.analyzeAudio(item) ?? ()
            async let thumbs: Void = self?.makeThumbnails(item) ?? ()
            _ = await (wave, thumbs)
        }
    }

    private func analyzeAudio(_ item: MediaItem) async {
        guard let audio = item.audio else {
            item.audioAnalyzed = true
            return
        }
        let asset = item.asset, track = audio.track, rate = item.envelopeRate
        let env = await Task.detached(priority: .userInitiated) {
            (try? MediaAnalyzer.envelope(asset: asset, track: track, rate: rate)) ?? []
        }.value
        item.envelope = env
        item.audioAnalyzed = true
        revision += 1
    }

    private func makeThumbnails(_ item: MediaItem) async {
        guard item.video != nil else { return }
        let gen = AVAssetImageGenerator(asset: item.asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 128)
        let interval = max(0.5, item.duration / 300)
        gen.requestedTimeToleranceBefore = CMTime(seconds: interval / 2, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: interval / 2, preferredTimescale: 600)
        item.thumbInterval = interval
        let times = stride(from: interval / 2, to: item.duration, by: interval).map { CMTime(seconds: $0, preferredTimescale: 600) }
        var batch = 0
        for await result in gen.images(for: times) {
            guard let cg = try? result.image else {
                if let last = item.thumbnails.last { item.thumbnails.append(last) }
                continue
            }
            item.thumbnails.append(NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height)))
            batch += 1
            if batch % 10 == 0 { revision += 1 }
        }
        revision += 1
    }

    // MARK: Editing

    static func overlaps(_ a: (Double, Double), _ b: Clip) -> Bool {
        b.start < a.1 - 1e-4 && b.end > a.0 + 1e-4
    }

    /// First start time ≥ desired where the clip fits without overlapping others.
    static func freeStart(for clip: Clip, in clips: [Clip], desired: Double) -> Double {
        var s = max(0, desired)
        var guardCount = 0
        while let o = clips.first(where: { $0.id != clip.id && overlaps((s, s + clip.duration), $0) }), guardCount < 10_000 {
            s = o.end
            guardCount += 1
        }
        return s
    }

    func splitAtPlayhead() {
        let t = snapToFrame(playhead)
        let under = allClips.filter { t > $0.start + 1e-4 && t < $0.end - 1e-4 }
        guard !under.isEmpty else {
            setStatus("Move the playhead over a clip to split it.")
            return
        }
        let selectedUnder = under.filter { selection.contains($0.id) }
        let targets = Set((selectedUnder.isEmpty ? under : selectedUnder).map(\.id))
        var newSelection: Set<UUID> = []
        commit { layers in
            for li in layers.indices {
                var out: [Clip] = []
                for c in layers[li].clips {
                    if targets.contains(c.id) {
                        var a = c
                        a.duration = t - c.start
                        var b = c
                        b.id = UUID()
                        b.start = t
                        b.sourceStart = c.sourceStart + (t - c.start)
                        b.duration = c.end - t
                        out += [a, b]
                        newSelection.insert(b.id)
                    } else {
                        out.append(c)
                    }
                }
                layers[li].clips = out
            }
        }
        selection = newSelection
        setStatus("Split \(targets.count) clip\(targets.count == 1 ? "" : "s") at \(timecode(t))")
    }

    func deleteSelected(ripple: Bool) {
        guard !selection.isEmpty else { return }
        let ids = selection
        commit { layers in
            for li in layers.indices {
                let removed = layers[li].clips.filter { ids.contains($0.id) }.sorted { $0.start > $1.start }
                layers[li].clips.removeAll { ids.contains($0.id) }
                if ripple {
                    for r in removed {
                        for ci in layers[li].clips.indices where layers[li].clips[ci].start >= r.end - 1e-4 {
                            layers[li].clips[ci].start -= r.duration
                        }
                    }
                }
            }
        }
        selection = []
    }

    func selectAll() { selection = Set(allClips.map(\.id)) }

    /// Moves clips to new layers / times. Target row == layers.count creates a new bottom layer.
    func moveClips(_ moves: [(id: UUID, layer: Int, start: Double)]) {
        commit { layers in
            var moving: [(Clip, Int, Double)] = []
            for m in moves {
                for li in layers.indices {
                    if let ci = layers[li].clips.firstIndex(where: { $0.id == m.id }) {
                        moving.append((layers[li].clips.remove(at: ci), m.layer, m.start))
                    }
                }
            }
            if moving.contains(where: { $0.1 >= layers.count }) {
                layers.append(Layer(name: nextLayerName(layers)))
            }
            for (clip, row, start) in moving.sorted(by: { $0.2 < $1.2 }) {
                let li = min(max(0, row), layers.count - 1)
                var c = clip
                c.start = Self.freeStart(for: c, in: layers[li].clips, desired: start)
                layers[li].clips.append(c)
            }
        }
    }

    /// Live trim during a drag (no undo step; the view records one on mouse-up).
    func trimLive(id: UUID, leftEdge: Bool, to time: Double) {
        guard let li = layerIndex(ofClip: id), let ci = layers[li].clips.firstIndex(where: { $0.id == id }),
              let m = media[layers[li].clips[ci].mediaID] else { return }
        var c = layers[li].clips[ci]
        let others = layers[li].clips.filter { $0.id != id }
        let minDur = frameDuration
        if leftEdge {
            let prevEnd = others.filter { $0.end <= c.start + 1e-4 }.map(\.end).max() ?? 0
            let lo = max(prevEnd, c.start - c.sourceStart)
            let t = min(max(time, lo), c.end - minDur)
            let delta = t - c.start
            c.start = t
            c.sourceStart += delta
            c.duration -= delta
        } else {
            let nextStart = others.filter { $0.start >= c.end - 1e-4 }.map(\.start).min() ?? .infinity
            let hi = min(nextStart, c.start + (m.duration - c.sourceStart))
            let t = max(min(time, hi), c.start + minDur)
            c.duration = t - c.start
        }
        layers[li].clips[ci] = c
        timelineDidChange()
    }

    // MARK: Silence removal

    func removeSilence(inLayer layerID: UUID) {
        guard let layer = layers.first(where: { $0.id == layerID }) else { return }
        removeSilence(clipIDs: Set(layer.clips.map(\.id)))
    }

    func removeSilenceFromSelectionOrAll() {
        removeSilence(clipIDs: selection.isEmpty ? Set(allClips.map(\.id)) : selection)
    }

    func removeSilence(clipIDs: Set<UUID>) {
        let targets = allClips.filter { clipIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        let pending = targets.compactMap { media[$0.mediaID] }.filter { !$0.audioAnalyzed }
        if !pending.isEmpty {
            setStatus("Still analysing audio of \(pending[0].name)… try again in a moment.")
            return
        }
        if targets.allSatisfy({ media[$0.mediaID]?.audio == nil }) {
            setStatus("The selected clip has no audio, so there is nothing to detect.")
            return
        }
        let settings = SilenceSettings.current
        let frame = frameDuration
        var cuts = 0
        var saved = 0.0
        var newSelection: Set<UUID> = []

        commit { layers in
            for li in layers.indices {
                var shift = 0.0
                var out: [Clip] = []
                for original in layers[li].clips.sorted(by: { $0.start < $1.start }) {
                    var c = original
                    c.start -= shift
                    guard clipIDs.contains(c.id), let m = media[c.mediaID], m.audio != nil, !m.envelope.isEmpty else {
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
                        newSelection.insert(c.id)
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
                        newSelection.insert(p.id)
                    }
                    if let first = keeps.first, let last = keeps.last {
                        cuts += keeps.count - 1
                        if first.0 > c.sourceStart + 1e-3 { cuts += 1 }
                        if last.1 < c.sourceEnd - 1e-3 { cuts += 1 }
                    } else {
                        cuts += 1
                    }
                    saved += removed
                    if settings.closeGaps { shift += removed }
                }
                layers[li].clips = out
            }
        }
        selection = newSelection
        if saved > 0 {
            setStatus(String(format: "Removed %d silent part%@ (%.1f s shorter). Undo with ⌘Z.", cuts, cuts == 1 ? "" : "s", saved))
        } else {
            setStatus("No silence found with the current threshold (\(Int(settings.thresholdDB)) dB). Adjust it in Settings (⌘,).")
        }
    }

    // MARK: Gaps

    /// The empty span on a layer that contains `time`, if a clip follows it.
    func gap(inLayer layerID: UUID, at time: Double) -> (start: Double, end: Double)? {
        guard let layer = layers.first(where: { $0.id == layerID }) else { return nil }
        guard !layer.clips.contains(where: { time > $0.start && time < $0.end }) else { return nil }
        let prevEnd = layer.clips.filter { $0.end <= time + 1e-4 }.map(\.end).max() ?? 0
        guard let nextStart = layer.clips.filter({ $0.start >= time - 1e-4 }).map(\.start).min(),
              nextStart - prevEnd > 1e-3 else { return nil }
        return (prevEnd, nextStart)
    }

    /// Moves everything after the gap left so it fills the empty space.
    func closeGap(inLayer layerID: UUID, at time: Double) {
        guard let g = gap(inLayer: layerID, at: time) else { return }
        let shift = g.end - g.start
        commit { layers in
            guard let li = layers.firstIndex(where: { $0.id == layerID }) else { return }
            for ci in layers[li].clips.indices where layers[li].clips[ci].start >= g.end - 1e-4 {
                layers[li].clips[ci].start -= shift
            }
        }
        setStatus(String(format: "Closed a %.2f s gap.", shift))
    }

    /// Pushes every clip on the layer together, starting at 0.
    func closeAllGaps(inLayer layerID: UUID) {
        commit { layers in
            guard let li = layers.firstIndex(where: { $0.id == layerID }) else { return }
            var t = 0.0
            for c in layers[li].clips.sorted(by: { $0.start < $1.start }) {
                if let ci = layers[li].clips.firstIndex(where: { $0.id == c.id }) {
                    layers[li].clips[ci].start = t
                    t += c.duration
                }
            }
        }
    }

    /// The layer that layer-wide commands act on.
    var activeLayer: Layer? {
        if let id = selectedLayerID, let l = layers.first(where: { $0.id == id }) { return l }
        let rows = Set(selection.compactMap { layerIndex(ofClip: $0) })
        if rows.count == 1, let r = rows.first { return layers[r] }
        return layers.count == 1 ? layers[0] : nil
    }

    /// Closes every gap in the selected layer (button / G / ⇧⌘G).
    func closeGapsInSelectedLayer() {
        guard let layer = activeLayer else {
            setStatus("Click a layer's name (or a clip on it) to select the layer first.")
            return
        }
        let clips = layer.clips.sorted { $0.start < $1.start }
        var t = 0.0, count = 0, total = 0.0
        for c in clips {
            if c.start - t > 1e-3 { count += 1; total += c.start - t }
            t = c.end
        }
        guard count > 0 else {
            setStatus("“\(layer.name)” has no gaps.")
            return
        }
        closeAllGaps(inLayer: layer.id)
        setStatus(String(format: "Closed %d gap%@ in “%@” (%.2f s).", count, count == 1 ? "" : "s", layer.name, total))
    }

    func hasGaps(inLayer layerID: UUID) -> Bool {
        guard let layer = layers.first(where: { $0.id == layerID }) else { return false }
        var t = 0.0
        for c in layer.clips.sorted(by: { $0.start < $1.start }) {
            if c.start - t > 1e-3 { return true }
            t = c.end
        }
        return false
    }

    // MARK: Layers

    func addLayer(at index: Int = 0) {
        commit { layers in layers.insert(Layer(name: nextLayerName(layers)), at: min(max(0, index), layers.count)) }
    }

    func deleteLayer(_ id: UUID) { commit { layers in layers.removeAll { $0.id == id } } }

    func toggleMute(_ id: UUID) {
        commit { layers in if let i = layers.firstIndex(where: { $0.id == id }) { layers[i].muted.toggle() } }
    }

    func toggleHidden(_ id: UUID) {
        commit { layers in if let i = layers.firstIndex(where: { $0.id == id }) { layers[i].hidden.toggle() } }
    }

    // MARK: Playback

    func timelineDidChange() {
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            self?.rebuildPlayerItem()
        }
    }

    private func rebuildPlayerItem() {
        let built = CompositionBuilder.build(layers: layers, media: media, project: projectMedia?.video, forExport: false)
        guard let asset = built.composition.copy() as? AVComposition else { return }
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = built.videoComposition?.copy() as? AVVideoComposition
        player.replaceCurrentItem(with: item)
        let time = playhead.cmTime
        isSeeking = true
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isSeeking = false
                if self.isPlaying { self.player.play() }
            }
        }
    }

    func togglePlay() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            guard duration > 0 else { return }
            if playhead >= duration - frameDuration { seek(to: 0) }
            isPlaying = true
            player.play()
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func seek(to t: Double) {
        playhead = min(max(0, t), max(duration, 0))
        let time = playhead.cmTime
        if isSeeking {
            pendingSeek = time
            return
        }
        performSeek(time)
    }

    private func performSeek(_ time: CMTime) {
        isSeeking = true
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isSeeking = false
                if let next = self.pendingSeek {
                    self.pendingSeek = nil
                    self.performSeek(next)
                } else if self.isPlaying {
                    self.player.play()
                }
            }
        }
    }

    func step(frames: Int) {
        pause()
        seek(to: snapToFrame(playhead) + Double(frames) * frameDuration)
    }

    // MARK: Keyboard

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handleKey(event) ? nil : event }
        }
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        guard let win = timelineView?.window, NSApp.keyWindow === win, exportState == nil else { return false }
        if win.firstResponder is NSText { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.contains(.command) || mods.contains(.control) { return false }
        let shift = mods.contains(.shift)
        switch e.keyCode {
        case 49: togglePlay(); return true                                   // space
        case 51, 117: deleteSelected(ripple: shift); return true             // delete / fwd delete
        case 123: step(frames: shift ? -Int(fps.rounded()) : -1); return true // ←
        case 124: step(frames: shift ? Int(fps.rounded()) : 1); return true   // →
        case 115: pause(); seek(to: 0); return true                          // home
        case 119: pause(); seek(to: duration); return true                   // end
        default: break
        }
        switch e.charactersIgnoringModifiers?.lowercased() {
        case "s", "b": splitAtPlayhead(); return true
        case "g": closeGapsInSelectedLayer(); return true
        case "=", "+": timelineView?.zoom(by: 1.5, anchorX: nil); return true
        case "-": timelineView?.zoom(by: 1 / 1.5, anchorX: nil); return true
        case "z" where shift: timelineView?.zoomToFit(); return true
        default: return false
        }
    }

    // MARK: Export

    func export() {
        guard let project = projectMedia, project.video != nil else {
            setStatus("Import a video before exporting.")
            return
        }
        guard duration > 0 else {
            setStatus("The timeline is empty.")
            return
        }
        pause()
        let ext = project.fileExtension.isEmpty ? "mov" : project.fileExtension
        let panel = NSSavePanel()
        panel.nameFieldStringValue = project.originalURL.deletingPathExtension().lastPathComponent + " (edited)." + ext
        panel.directoryURL = project.originalURL.deletingLastPathComponent()
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .movie]
        panel.message = "Exports with the same settings as \(project.name): \(project.formatSummary)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        startExport(to: url)
    }

    func startExport(to url: URL) {
        guard let project = projectMedia else { return }
        let exporter = Exporter()
        self.exporter = exporter
        exportState = ExportState(url: url)
        let layers = self.layers, media = self.media
        Task {
            do {
                try await exporter.run(layers: layers, media: media, project: project, to: url) { p in
                    Task { @MainActor [weak self] in
                        if self?.exportState?.finished == false { self?.exportState?.progress = p }
                    }
                }
                exportState?.progress = 1
                exportState?.finished = true
            } catch is CancellationError {
                exportState = nil
            } catch {
                exportState?.error = error.localizedDescription
            }
        }
    }

    func cancelExport() {
        exporter?.cancel()
        if exportState?.finished == true || exportState?.error != nil { exportState = nil }
    }
}
