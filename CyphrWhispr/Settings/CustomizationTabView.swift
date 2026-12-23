import SwiftUI
import KeyboardShortcuts

struct CustomizationTabView: View {
    @EnvironmentObject private var prefs: PreferencesStore
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @StateObject private var previewPill = PillViewModel()
    @ObservedObject private var velvet = VelvetStore.shared
    @State private var replay = 0
    @State private var previewState = PreviewState.listening

    private enum PreviewState: String, CaseIterable {
        case listening = "Listening", pause = "Pause", finishing = "Finishing"
    }

    var body: some View {
        SolarPage(title: "Dictation pill", subtitle: "See how the pill responds to your voice.") {
            stage.padding(.bottom, CWSpace.inset)
            Row3(label: "Pill size", sub: "Drag the pill during dictation to move it.") {
                Segmented3(value: $prefs.pillSize, options: PreferencesStore.PillSize.allCases.map {
                    ($0, $0.rawValue.capitalized)
                })
            }
            Row3(label: "Preview state", sub: "Simulated audio only.") {
                Segmented3(value: $previewState, options: PreviewState.allCases.map { ($0, $0.rawValue) })
            }
            Row3(label: "Motion", sub: systemReduced ? "Reduce Motion is on in macOS." : "Keep the status visible with less movement.") {
                Segmented3(value: Binding(get: { systemReduced || prefs.reducePillMotion },
                                          set: { prefs.reducePillMotion = $0 }),
                           options: [(false, "Full"), (true, "Reduced")])
                    .disabled(systemReduced)
            }
            Row3(label: "Pill style", sub: styleHint) {
                Segmented3(value: Binding(get: { velvet.unavailable ? .classic : prefs.pillStyle },
                                          set: { prefs.pillStyle = $0 }),
                           options: PreferencesStore.PillStyle.allCases.map { ($0, $0.title) })
                    .disabled(velvet.unavailable)
            }
            if prefs.pillStyle == .classic || velvet.unavailable {
                Row3(label: "Classic rim", sub: "Pick a colour or enter a hex code.") {
                    HStack(spacing: CWSpace.inset) {
                        ForEach(AccentPreset.presets) { preset in
                            Swatch3(preset: preset, accentHex: $prefs.accentHex).accessibilityLabel(preset.name)
                        }
                        HexPicker3(hex: $prefs.accentHex)
                    }
                }
            }
            HStack {
                Text(KeyboardShortcuts.getShortcut(for: .toggleDictation)?.description ?? "No shortcut")
                Text("  /  \(prefs.activationMode.displayName)")
                Spacer()
                Text(prefs.activeModelName)
            }
            .font(CWFont.mono(size: 12)).foregroundColor(.cwFg2).padding(.top, CWSpace.heading)
        }
    }

    private var styleHint: String {
        if velvet.unavailable { return "Metal is unavailable. Showing Classic." }
        return prefs.pillStyle == .classic ? "Black capsule with a custom rim." : "Liquid light and a golden rim."
    }

    private var stage: some View {
        ZStack {
            SolarBackdrop()
            PillView(viewModel: previewPill, prefs: prefs)
                .accessibilityHidden(true)
                .task(id: "\(replay)-\(previewState.rawValue)") {
                    previewPill.beginRecording(firstWave: (replay % 8) * 3)
                    switch previewState {
                    case .finishing: previewPill.phase = .processing
                    case .pause: previewPill.level = 0
                    case .listening:
                        let samples: [Float] = [0, 0.62, 0.94, 0.47, 0.76, 0.32, 0, 0, 0, 0, 0.72, 0.98, 0.56, 0]
                        do {
                            for n in 0..<60 {
                                try await Task.sleep(for: .milliseconds(140))
                                previewPill.level = samples[n % samples.count]
                            }
                            previewPill.phase = .processing
                            try await Task.sleep(for: .seconds(VelvetFrame.passDuration))
                        } catch { return }
                        previewPill.phase = .idle
                    }
                }
        }
        .frame(maxWidth: .infinity).frame(height: SettingsDesign.previewHeight)
        .overlay(alignment: .topLeading) {
            Text("CW / 01  ·  PREVIEW").tracking(0.7).padding(CWSpace.s4)
        }
        .overlay(alignment: .bottomTrailing) {
            Button { replay &+= 1 } label: {
                Label("Replay", systemImage: "arrow.counterclockwise")
                    .padding(.horizontal, CWSpace.inset).padding(.vertical, CWSpace.tight)
                    .background(Color.cwBg.opacity(0.78), in: Capsule())
            }
            .buttonStyle(.plain).padding(CWSpace.s3)
        }
        .font(CWFont.mono(size: 11, weight: .medium)).foregroundStyle(Color.cwFg1)
        .clipShape(RoundedRectangle(cornerRadius: CWRadius.banner))
    }
}
