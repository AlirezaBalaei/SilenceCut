import AVFoundation
import Foundation

// Started as `silencecut` or with a command (see CLI.swift): the command-line tool.
// `SilenceCut --selftest <input> <output>` exercises import → silence removal → split →
// layering → export without the UI. Otherwise launch the app.
let args = CommandLine.arguments
if CLI.shouldHandle(args) {
    CLI.start(args)
} else if let i = args.firstIndex(of: "--selftest"), args.count > i + 2 {
    let input = URL(fileURLWithPath: args[i + 1])
    let output = URL(fileURLWithPath: args[i + 2])
    Task { @MainActor in
        await SelfTest.run(input: input, output: output)
        exit(0)
    }
    RunLoop.main.run()
} else {
    SilenceCutApp.main()
}

@MainActor
enum SelfTest {
    static func run(input: URL, output: URL) async {
        SilenceSettings.registerDefaults()
        let m = EditorModel()
        await m.importMediaAsync(urls: [input])
        for t in m.analysisTasks.values { await t.value }
        guard let item = m.projectMedia else { print("FAIL: import"); exit(1) }
        print("source:", item.formatSummary, "duration", item.duration, "envelope", item.envelope.count)

        m.removeSilenceFromSelectionOrAll()
        print("after silence removal:", m.statusMessage)
        for c in m.layers[0].clips {
            print(String(format: "  clip src %.3f–%.3f at %.3f", c.sourceStart, c.sourceEnd, c.start))
        }

        // Split the first clip in the middle and move the right half to a new top layer, leaving a gap.
        if let first = m.layers[0].clips.first {
            m.selection = [first.id]
            m.playhead = first.start + first.duration / 2
            m.splitAtPlayhead()
            if let moved = m.selection.first {
                m.addLayer(at: 0)
                m.moveClips([(moved, 0, m.duration + 1)])
            }
        }
        print("layers:", m.layers.map { "\($0.name)=\($0.clips.count)" }, "duration", m.duration)
        m.undo(); m.redo()

        // Delete a middle clip, then close the gap it left.
        let base = m.layers[m.layers.count - 1]
        if base.clips.count >= 3 {
            let sorted = base.clips.sorted { $0.start < $1.start }
            let mid = sorted[1]
            m.selection = [mid.id]
            m.deleteSelected(ripple: false)
            let before = m.layers[m.layers.count - 1].clips.map(\.start).sorted()
            m.closeGap(inLayer: base.id, at: mid.start + mid.duration / 2)
            let after = m.layers[m.layers.count - 1].clips.map(\.start).sorted()
            print("close gap:", before, "->", after, m.statusMessage)
        }

        // Make two gaps, then close every gap in the selected layer.
        let layer = m.layers[m.layers.count - 1]
        let ordered = layer.clips.sorted { $0.start < $1.start }
        if ordered.count >= 5 {
            m.selection = [ordered[1].id, ordered[3].id]
            m.deleteSelected(ripple: false)
            m.selection = []
            m.selectedLayerID = layer.id
            m.closeGapsInSelectedLayer()
            print("close all gaps:", m.statusMessage, "hasGaps:", m.hasGaps(inLayer: layer.id))
        }

        m.startExport(to: output)
        while let s = m.exportState, !s.finished, s.error == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let err = m.exportState?.error { print("FAIL export:", err); exit(1) }

        let out = try? await MediaItem.load(url: output)
        print("output:", out?.formatSummary ?? "unreadable", "duration", out?.duration ?? 0)
    }
}
