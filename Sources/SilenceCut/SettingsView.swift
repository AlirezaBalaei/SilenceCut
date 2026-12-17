import SwiftUI

struct SettingsView: View {
    @AppStorage("silenceThresholdDB") private var threshold = -40.0
    @AppStorage("minSilenceDuration") private var minSilence = 0.5
    @AppStorage("marginBefore") private var marginBefore = 0.15
    @AppStorage("marginAfter") private var marginAfter = 0.2
    @AppStorage("closeGaps") private var closeGaps = true

    var body: some View {
        Form {
            Section {
                row("Silence threshold", value: $threshold, range: -70...(-10), step: 1, format: "%.0f dB")
                Text("Audio quieter than this counts as silence. The waveform turns grey below it. Raise it (e.g. −30 dB) for noisy recordings.")
                    .font(.caption).foregroundStyle(.secondary)
                row("Minimum silence length", value: $minSilence, range: 0.1...3, step: 0.05, format: "%.2f s")
                Text("Pauses shorter than this are kept.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Silence detection") }

            Section {
                row("Margin before speech", value: $marginBefore, range: 0...1, step: 0.01, format: "%.2f s")
                row("Margin after speech", value: $marginAfter, range: 0...1, step: 0.01, format: "%.2f s")
                Text("How much of the silence is kept next to every non-silent part, so cuts don’t clip words.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Margins") }

            Section {
                Toggle("Close the gaps after removing silence", isOn: $closeGaps)
                Text("When on, the remaining parts are pushed together and later clips on the same layer move left.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Restore Defaults") {
                    threshold = -40; minSilence = 0.5; marginBefore = 0.15; marginAfter = 0.2; closeGaps = true
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, format: String) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range, step: step)
                Text(String(format: format, value.wrappedValue))
                    .monospacedDigit()
                    .frame(width: 64, alignment: .trailing)
            }
            .frame(width: 260)
        }
    }
}
