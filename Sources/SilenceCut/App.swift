import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    /// Files dropped on the Dock icon or opened with "Open With".
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in EditorModel.shared.importMedia(urls: urls) }
    }
}

struct SilenceCutApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = EditorModel.shared

    init() { SilenceSettings.registerDefaults() }

    var body: some Scene {
        Window("SilenceCut", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 640)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1400, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Import Video…") { model.showImportPanel() }.keyboardShortcut("i")
                Button("Export…") { model.export() }.keyboardShortcut("e")
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(model.undoStack.isEmpty)
                Button("Redo") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(model.redoStack.isEmpty)
            }
            CommandMenu("Clip") {
                Button("Split at Playhead  (S)") { model.splitAtPlayhead() }.keyboardShortcut("b")
                Button("Remove Silent Parts") { model.removeSilenceFromSelectionOrAll() }.keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Close All Gaps in Selected Layer  (G)") { model.closeGapsInSelectedLayer() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Divider()
                Button("Select All Clips") { model.selectAll() }.keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Delete  (⌫)") { model.deleteSelected(ripple: false) }
                Button("Ripple Delete  (⇧⌫)") { model.deleteSelected(ripple: true) }
                Divider()
                Button("Add Layer") { model.addLayer() }.keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandMenu("Playback") {
                Button("Play / Pause  (Space)") { model.togglePlay() }
                Button("Go to Start") { model.pause(); model.seek(to: 0) }.keyboardShortcut(.home, modifiers: [])
                Divider()
                Button("Zoom In") { model.timelineView?.zoom(by: 1.5, anchorX: nil) }.keyboardShortcut("=")
                Button("Zoom Out") { model.timelineView?.zoom(by: 1 / 1.5, anchorX: nil) }.keyboardShortcut("-")
                Button("Zoom to Fit") { model.timelineView?.zoomToFit() }.keyboardShortcut("0")
            }
        }

        Settings {
            SettingsView()
                .preferredColorScheme(.dark)
        }
    }
}
