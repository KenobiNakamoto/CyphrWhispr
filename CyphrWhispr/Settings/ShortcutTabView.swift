import SwiftUI
import AppKit
import KeyboardShortcuts

/// Settings → Shortcut. One "Global hotkey" card: the activation recorder
/// (real `KeyboardShortcuts.Recorder` styled inside a v2 glass keycap
/// shell), the inhibit-while-typing toggle, and a per-app overrides row
/// marked as planned.
struct ShortcutTabView: View {
    @EnvironmentObject private var prefs: PreferencesStore

    var body: some View {
        SolarPage(title: "Dictation", subtitle: "Choose how to start recording and which language to listen for.") {
            Card3(title: "Controls") {
                Row3(label: "Keyboard shortcut", sub: "Click the field, then press a new combination.") {
                    ShortcutRecorderField()
                }
                Row3(label: "Activation", sub: prefs.activationMode == .toggle
                     ? "Press once to start and again to stop."
                     : "Hold the shortcut while you speak. Release to stop.") {
                    Segmented3(value: $prefs.activationMode, options: [(.pushToTalk, "Hold"), (.toggle, "Toggle")])
                }
                Row3(label: "Ignore shortcut in this app",
                     sub: "Keep typing in fields like History search without starting dictation.", isLast: true) {
                    Toggle3(isOn: $prefs.inhibitWhileTyping, label: "Ignore shortcut in this app")
                }
            }
            Card3(title: "Speech") {
                Row3(label: "Language", sub: dictationLanguageHint) { languageMenu }
                Row3(label: "Speech model", sub: prefs.activeModelName, isLast: true) {
                    CWButton(title: "Manage models", variant: .ghost) { SettingsView.open(.models) }
                }
            }
        }
    }

    @ViewBuilder private var languageMenu: some View {
        let enabled = prefs.activeModelSupportsLanguageChoice
        Menu {
            Button {
                prefs.selectedLanguageCode = TranscriptionLanguageMode.autoCode
            } label: {
                HStack {
                    Text("Auto-detect — lock per session")
                    if prefs.effectiveLanguageCode == TranscriptionLanguageMode.autoCode {
                        Image(systemName: "checkmark")
                    }
                }
            }
            Button {
                prefs.selectedLanguageCode = TranscriptionLanguageMode.autoPerPhraseCode
            } label: {
                HStack {
                    Text("Auto-detect — per phrase (experimental)")
                    if prefs.effectiveLanguageCode == TranscriptionLanguageMode.autoPerPhraseCode {
                        Image(systemName: "checkmark")
                    }
                }
            }
            Divider()
            ForEach(TranscriptionLanguageCatalog.supported, id: \.code) { lang in
                let label = lang.nativeName.map { "\(lang.displayName) — \($0)" } ?? lang.displayName
                Button {
                    prefs.selectedLanguageCode = lang.code
                } label: {
                    HStack {
                        Text(label)
                        if prefs.effectiveLanguageCode == lang.code {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: CWSpace.s2) {
                Text(currentLanguageDisplay)
                    .font(CWFont.body(size: CWFont.s12, weight: .medium))
                    .foregroundColor(enabled ? .cwFg1 : .cwFg3)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(enabled ? .cwFg2 : .cwFg3)
            }
            .padding(.horizontal, CWSpace.s3)
            .padding(.vertical, CWSpace.tight)
            .background(
                RoundedRectangle(cornerRadius: CWRadius.sm, style: .continuous)
                    .fill(Color.white.opacity(enabled ? 0.05 : 0.02))
                    .overlay(
                        RoundedRectangle(cornerRadius: CWRadius.sm, style: .continuous)
                            .stroke(Color.cwBorder.opacity(enabled ? 1.0 : 0.4),
                                    lineWidth: 1)
                    )
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .disabled(!enabled)
        .fixedSize()
    }

    private var currentLanguageDisplay: String { prefs.dictationLanguageName }

    private var dictationLanguageHint: String {
        guard prefs.activeModelSupportsLanguageChoice else { return "Choose a multilingual model to change this." }
        switch prefs.effectiveLanguageCode {
        case TranscriptionLanguageMode.autoCode: return "Detect the language once per recording."
        case TranscriptionLanguageMode.autoPerPhraseCode: return "Detect language changes after natural pauses."
        default: return "Use the same language for every recording."
        }
    }
}

extension PreferencesStore {
    var activeModelName: String { ModelCatalog.model(id: activeModelID)?.displayName ?? activeModelID }

    var dictationLanguageName: String {
        switch effectiveLanguageCode {
        case TranscriptionLanguageMode.autoCode: return "Auto-detect"
        case TranscriptionLanguageMode.autoPerPhraseCode: return "Auto per phrase"
        default: return TranscriptionLanguageCatalog.language(for: effectiveLanguageCode)?.displayName
                     ?? effectiveLanguageCode
        }
    }
}

private struct ShortcutRecorderField: View {
    @EnvironmentObject private var prefs: PreferencesStore

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: CWRadius.control, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.04),
                                 Color.white.opacity(0.02)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CWRadius.control, style: .continuous)
                        .stroke(Color.cwBorder, lineWidth: 1)
                )

            KeyboardShortcuts.Recorder("", name: .toggleDictation)
                .controlSize(.large)
                .padding(.horizontal, CWSpace.s2)
                .padding(.vertical, CWSpace.fine)
        }
        .frame(width: 200, height: 42)
    }
}
