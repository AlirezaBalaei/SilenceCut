import AVKit
import SwiftUI

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .none
        v.videoGravity = .resizeAspect
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {}
}

struct ContentView: View {
    @Environment(EditorModel.self) private var model

    var body: some View {
        VSplitView {
            preview
                .frame(minHeight: 220, idealHeight: 420)
            TimelineRepresentable(model: model, layers: model.layers, playhead: model.playhead,
                                  selection: model.selection, selectedLayer: model.selectedLayerID, pps: model.pps, revision: model.revision,
                                  isPlaying: model.isPlaying)
                .frame(minHeight: 200, idealHeight: 300)
        }
        .toolbar { toolbar }
        .sheet(isPresented: Binding(get: { model.exportState != nil }, set: { if !$0 { model.cancelExport() } })) {
            ExportSheet()
        }
        .onAppear { model.installKeyMonitor() }
        .navigationTitle(model.projectMedia?.name ?? "SilenceCut")
    }

    private var preview: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                PlayerView(player: model.player)
                if model.allClips.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "film.stack").font(.system(size: 44)).foregroundStyle(.secondary)
                        Text("Drop a video here").font(.title3)
                        Button("Import Video…") { model.showImportPanel() }
                            .controlSize(.large)
                    }
                    .padding(40)
                    .background(model.dropTargeted ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                model.importMedia(urls: urls)
                return true
            } isTargeted: { model.dropTargeted = $0 }

            transport
        }
    }

    private var transport: some View {
        HStack(spacing: 14) {
            Button { model.step(frames: -1) } label: { Image(systemName: "backward.frame.fill") }
                .help("Previous frame (←)")
            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 20)
            }
            .help("Play / Pause (Space)")
            Button { model.step(frames: 1) } label: { Image(systemName: "forward.frame.fill") }
                .help("Next frame (→)")
            Text("\(model.timecode(model.playhead)) / \(model.timecode(model.duration))")
                .font(.system(.body, design: .monospaced))
            Spacer()
            if !model.statusMessage.isEmpty {
                Text(model.statusMessage)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transition(.opacity)
            }
            Spacer()
            if let p = model.projectMedia {
                Text("Export format: \(p.formatSummary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("Export reproduces the settings of \(p.name)")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.showImportPanel() } label: { Label("Import", systemImage: "plus.rectangle.on.rectangle") }
                .help("Import video (⌘I)")
        }
        ToolbarItemGroup {
            Button { model.splitAtPlayhead() } label: { Label("Split", systemImage: "scissors") }
                .help("Split at playhead (S)")
            Button { model.removeSilenceFromSelectionOrAll() } label: { Label("Remove Silence", systemImage: "waveform.badge.minus") }
                .help("Remove silent parts from the selected clips (or every clip if none is selected)")
            Button { model.closeGapsInSelectedLayer() } label: { Label("Close Gaps", systemImage: "arrow.left.to.line") }
                .help("Remove all gaps in the selected layer (G)")
                .disabled(model.activeLayer == nil)
            Button { model.deleteSelected(ripple: false) } label: { Label("Delete", systemImage: "trash") }
                .help("Delete selected clips (⌫). Shift-⌫ closes the gap.")
                .disabled(model.selection.isEmpty)
            Button { model.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(model.undoStack.isEmpty)
            Button { model.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(model.redoStack.isEmpty)
            Slider(value: Binding(get: { log(model.pps) }, set: { model.pps = exp($0) }), in: log(0.2)...log(1000))
                .frame(width: 130)
                .help("Timeline zoom (⌥-scroll or pinch)")
            Button { model.addLayer() } label: { Label("Add Layer", systemImage: "square.stack.3d.up") }
                .help("Add an empty layer on top")
            Button { model.export() } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .buttonStyle(.borderedProminent)
                .help("Export with the same settings as the imported video (⌘E)")
                .disabled(model.allClips.isEmpty)
        }
    }
}

struct ExportSheet: View {
    @Environment(EditorModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let s = model.exportState {
                if let err = s.error {
                    Label("Export failed", systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.red)
                    Text(err).textSelection(.enabled)
                    HStack { Spacer(); Button("Close") { model.exportState = nil }.keyboardShortcut(.defaultAction) }
                } else if s.finished {
                    Label("Export finished", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                    Text(s.url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    HStack {
                        Spacer()
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([s.url])
                            model.exportState = nil
                        }
                        Button("Done") { model.exportState = nil }.keyboardShortcut(.defaultAction)
                    }
                } else {
                    Text("Exporting “\(s.url.lastPathComponent)”").font(.headline)
                    if let p = model.projectMedia {
                        Text(p.formatSummary).font(.caption).foregroundStyle(.secondary)
                    }
                    ProgressView(value: s.progress)
                    HStack {
                        Text("\(Int(s.progress * 100))%").monospacedDigit()
                        Spacer()
                        Button("Cancel") { model.cancelExport() }.keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}
