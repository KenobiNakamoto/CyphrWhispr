import Foundation
import SwiftUI
import AppKit

/// The app-facing front door to the encrypted transcription history.
///
/// A `@MainActor ObservableObject` the History tab binds to directly. It owns
/// the `HistoryStore` actor, translates `PreferencesStore` retention settings
/// into a `RetentionPolicy`, and runs the enable/disable lifecycle:
///
///   • **enable**  — generate a BIP-39 phrase (first time only), store it in
///     the Keychain, open the vault.
///   • **disable** — close the vault, stop recording. The phrase and the
///     encrypted file are kept, so re-enabling later reopens the same history.
///
/// `AppCoordinator` calls `record(text:sourceApp:)` once per finished
/// dictation; everything else here drives Settings → History.
@MainActor
final class HistoryService: ObservableObject {
    static let shared = HistoryService()

    /// Entries shown in the History tab — newest first, or the filtered set
    /// while a search is active.
    @Published private(set) var entries: [HistoryRecord] = []

    /// Total stored entry count, ignoring any active search filter.
    @Published private(set) var totalCount = 0

    /// True once the vault is open and ready to record into and browse.
    @Published private(set) var isReady = false

    /// Human-readable message from the last failed vault operation, surfaced
    /// in the History tab. Nil when the last operation succeeded.
    @Published private(set) var lastError: String?

    private var store: HistoryStore?
    private let prefs = PreferencesStore.shared
    private let vaultURL = AppSupportPaths.historyVaultURL

    /// The search string currently applied, so a post-insert refresh re-runs
    /// the filter instead of clobbering it with the full recent list.
    private var activeQuery = ""

    private init() {}

    // MARK: - Lifecycle

    /// Called once at app launch. If history was left enabled in a previous
    /// session, reopen the vault, prune per policy, and load recent entries.
    func bootstrap() {
        guard prefs.historyEnabled, HistoryKeychain.hasMnemonic else { return }
        Task { await openVault() }
    }

    /// Turn history recording on. On the very first enable this generates the
    /// BIP-39 recovery phrase and returns it so the caller can show the
    /// one-time backup sheet; on a later re-enable it returns `nil` (the
    /// phrase already exists and must not be shown again unprompted).
    @discardableResult
    func enableHistory() -> String? {
        var freshPhrase: String?
        let existing: String?
        do {
            existing = try HistoryKeychain.readMnemonic()
        } catch {
            // Keychain unreadable (access denied, locked) — NOT "no key".
            // Stop here rather than replace the key of an existing vault.
            lastError = Self.describe(error)
            return nil
        }
        if existing == nil {
            do {
                let mnemonic = try BIP39.generateMnemonic()
                try HistoryKeychain.storeMnemonic(mnemonic)
                freshPhrase = mnemonic
            } catch {
                lastError = Self.describe(error)
                return nil
            }
        }
        prefs.historyEnabled = true
        Task { await openVault() }
        return freshPhrase
    }

    /// Stop recording and close the vault. The encrypted file and the
    /// Keychain phrase are deliberately kept — disabling is a pause, not a
    /// delete. Use `clearHistory()` to actually erase entries.
    func disableHistory() {
        prefs.historyEnabled = false
        store = nil            // dropping the last reference closes the connection
        entries = []
        totalCount = 0
        isReady = false
        activeQuery = ""
    }

    // MARK: - Recording

    /// Append a finished dictation. Fire-and-forget and best-effort: any
    /// failure is recorded in `lastError` but never propagated into the
    /// dictation/paste path. No-op when history is disabled or empty text.
    func record(text: String, sourceApp: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard prefs.historyEnabled, !trimmed.isEmpty, let store else { return }
        let policy = retentionPolicy
        Task {
            do {
                try await store.insert(text: text, sourceApp: sourceApp)
                _ = try await store.prune(policy: policy)
                await reload(store)
            } catch {
                lastError = Self.describe(error)
            }
        }
    }

    // MARK: - Browsing

    /// Filter the visible entries by full-text search. An empty query shows
    /// the full recent list again.
    func search(_ query: String) {
        activeQuery = query
        guard let store else { return }
        Task {
            do {
                let results = try await store.search(query)
                guard prefs.historyEnabled, self.store === store, activeQuery == query else { return }
                entries = results
            } catch {
                lastError = Self.describe(error)
            }
        }
    }

    /// Permanently delete every stored entry. The vault file and the recovery
    /// phrase remain, so recording can continue into an empty vault.
    func clearHistory() {
        guard let store else { return }
        activeQuery = ""   // an empty vault has nothing to keep filtered
        Task {
            do {
                try await store.clearAll()
                await reload(store)
            } catch {
                lastError = Self.describe(error)
            }
        }
    }

    /// Permanently delete one entry.
    func deleteEntry(_ id: Int64) {
        guard let store else { return }
        // Drop it from the visible list at once; the reload confirms it.
        entries.removeAll { $0.id == id }
        Task {
            do {
                try await store.delete(id: id)
                await reload(store)
            } catch {
                lastError = Self.describe(error)
                await reload(store)
            }
        }
    }

    // MARK: - File transcripts
    //
    // Full file transcripts behind "Reopen" (Settings → Transcribe) live in
    // the encrypted vault. While History is off nothing is saved, and Reopen
    // falls back to transcribing the source file again.

    /// Save an encoded file transcript. No-op unless the vault is open.
    func saveFileTranscript(_ payload: Data, id: UUID) {
        guard prefs.historyEnabled, let store else { return }
        Task {
            do {
                try await store.saveFileTranscript(archiveID: id.uuidString, payload: payload)
            } catch {
                lastError = Self.describe(error)
            }
        }
    }

    /// The encoded file transcript for `id`, or nil (History off, or none saved).
    func loadFileTranscript(id: UUID) async -> Data? {
        guard prefs.historyEnabled, let store else { return nil }
        return try? await store.fileTranscript(archiveID: id.uuidString)
    }

    /// Remove a saved file transcript. No-op unless the vault is open.
    func deleteFileTranscript(id: UUID) {
        guard let store else { return }
        Task { try? await store.deleteFileTranscript(archiveID: id.uuidString) }
    }

    // MARK: - Restore

    enum RestoreError: Error, Equatable {
        /// Not a valid BIP-39 phrase (word not in the list, wrong count, or
        /// checksum mismatch).
        case invalidPhrase
        /// No vault file at the standard location and none was chosen.
        case noVault
        /// The phrase is valid but does not unlock this vault.
        case wrongPhrase
    }

    /// Reopen History with the user's 12-word recovery phrase — after a new
    /// Mac, a reinstall, or a lost Keychain item.
    ///
    /// `vaultFile` is an optional backup copy of `vault.db` to bring in. The
    /// phrase is checked against the vault BEFORE anything is changed:
    ///   • a wrong phrase changes nothing;
    ///   • an existing vault being replaced by `vaultFile` is renamed, never
    ///     deleted (`vault-replaced-<date>.db` in the same folder);
    ///   • only a phrase that opens the vault is written to the Keychain.
    func restore(phrase: String, vaultFile: URL?) async throws {
        let mnemonic: String
        do {
            mnemonic = try BIP39.validate(phrase).joined(separator: " ")
        } catch {
            throw RestoreError.invalidPhrase
        }

        let fm = FileManager.default
        let folder = vaultURL.deletingLastPathComponent()

        // 1. Pick the file to test: a copy of the chosen backup, or the
        //    vault already in place.
        var candidate = vaultURL
        if let vaultFile {
            candidate = folder.appendingPathComponent("vault-restore-\(UUID().uuidString).db")
            try fm.copyItem(at: vaultFile, to: candidate)
        } else if !fm.fileExists(atPath: vaultURL.path) {
            throw RestoreError.noVault
        }

        // 2. Prove the phrase opens it. `HistoryStore` would create an empty
        //    database at a missing path, which is why existence is checked
        //    above. The test connection closes when `probe` goes out of scope.
        do {
            let probe = try HistoryStore(vaultURL: candidate, mnemonic: mnemonic)
            _ = try await probe.count()
        } catch {
            if candidate != vaultURL { try? fm.removeItem(at: candidate) }
            if case HistoryStoreError.wrongKey = error { throw RestoreError.wrongPhrase }
            throw error
        }

        // 3. Close the current vault before files move or the key changes.
        store = nil
        isReady = false
        entries = []
        totalCount = 0
        activeQuery = ""

        // 4. Put the restored file in place, keeping any vault it replaces.
        if candidate != vaultURL {
            if fm.fileExists(atPath: vaultURL.path) {
                let stamp = ISO8601DateFormatter().string(from: Date())
                    .replacingOccurrences(of: ":", with: "-")
                try fm.moveItem(at: vaultURL,
                                to: folder.appendingPathComponent("vault-replaced-\(stamp).db"))
            }
            try fm.moveItem(at: candidate, to: vaultURL)
        }

        // 5. Save the proven phrase and reopen.
        try HistoryKeychain.storeMnemonic(mnemonic)
        prefs.historyEnabled = true
        await openVault()
    }

    /// Re-apply the current retention policy immediately. Called when the
    /// user changes a retention setting in the History tab so pruning is
    /// visible at once, rather than waiting for the next dictation.
    func applyRetentionNow() {
        guard let store else { return }
        let policy = retentionPolicy
        Task {
            do {
                _ = try await store.prune(policy: policy)
                await reload(store)
            } catch {
                lastError = Self.describe(error)
            }
        }
    }

    /// Reveal the encrypted vault file in Finder.
    func revealVaultInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([vaultURL])
    }

    /// The stored recovery phrase, for the "show my recovery phrase" affordance.
    var recoveryPhrase: String? { HistoryKeychain.loadMnemonic() }

    // MARK: - Internals

    /// Open (or create) the vault using the Keychain-stored phrase, prune it,
    /// and load the recent entries.
    ///
    /// `HistoryStore.init` does its SQLite work synchronously on this actor
    /// (the main actor). That's a deliberate, acceptable trade: opening a
    /// local SQLite file is sub-millisecond, and it keeps the open path free
    /// of detached-task plumbing.
    private func openVault() async {
        guard let mnemonic = HistoryKeychain.loadMnemonic() else {
            lastError = "No recovery phrase found — history can't be opened."
            return
        }
        do {
            let store = try HistoryStore(vaultURL: vaultURL, mnemonic: mnemonic)
            _ = try await store.prune(policy: retentionPolicy)
            guard prefs.historyEnabled else { return }
            self.store = store
            isReady = true
            lastError = nil
            await reload(store)
            await importLegacyFileTranscripts(into: store)
        } catch {
            lastError = Self.describe(error)
            isReady = false
        }
    }

    /// Move plain-JSON file transcripts written by older builds into the
    /// encrypted vault, then move each JSON file to the Trash (recoverable,
    /// not deleted). A file stays where it is if its import fails.
    private func importLegacyFileTranscripts(into store: HistoryStore) async {
        let fm = FileManager.default
        let folder = AppSupportPaths.legacyTranscriptsRoot
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasSuffix(".json") {
            let archiveID = String(name.dropLast(".json".count))
            guard UUID(uuidString: archiveID) != nil else { continue }
            let file = folder.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: file) else { continue }
            do {
                try await store.saveFileTranscript(archiveID: archiveID, payload: data)
                try fm.trashItem(at: file, resultingItemURL: nil)
            } catch {
                continue
            }
        }
        // Remove the folder only when nothing is left in it.
        if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? fm.removeItem(at: folder)
        }
    }

    /// Refresh `entries` + `totalCount` from the store, honouring any active
    /// search filter so a post-insert refresh doesn't drop the user's query.
    private func reload(_ store: HistoryStore) async {
        do {
            let query = activeQuery
            let count = try await store.count()
            let results = query.isEmpty ? try await store.recent() : try await store.search(query)
            guard prefs.historyEnabled, self.store === store, activeQuery == query else { return }
            totalCount = count
            entries = results
        } catch {
            lastError = Self.describe(error)
        }
    }

    /// Map the user's retention preference onto the store's policy type.
    private var retentionPolicy: RetentionPolicy {
        switch prefs.historyRetention {
        case .forever: return .keepForever
        case .days:    return .maxAge(days: prefs.historyRetentionDays)
        case .entries: return .maxEntries(prefs.historyRetentionEntryLimit)
        }
    }

    /// User-facing sentence for an error thrown by `restore` (Restore sheet).
    static func message(for error: Error) -> String { describe(error) }

    /// Turn an internal error into a sentence fit for the History tab.
    private static func describe(_ error: Error) -> String {
        switch error {
        case HistoryStoreError.wrongKey:
            return "The saved recovery phrase doesn't match this vault."
        case HistoryStoreError.openFailed(let detail):
            return "Couldn't open the history vault — \(detail)."
        case HistoryStoreError.sql(let detail):
            return "History database error — \(detail)."
        case BIP39.BIP39Error.entropyGenerationFailed:
            return "Couldn't generate a secure recovery phrase."
        case RestoreError.invalidPhrase:
            return "That is not a valid recovery phrase. Check each word and the word order."
        case RestoreError.noVault:
            return "No History vault on this Mac. Choose a vault file from a backup."
        case RestoreError.wrongPhrase:
            return "This recovery phrase does not open the vault. Nothing was changed."
        case HistoryKeychain.KeychainError.unexpectedStatus(let status):
            return "Couldn't read or save the History key in the Keychain (error \(status)). "
                + "Allow CyphrWhispr in the Keychain prompt, then try again."
        default:
            return error.localizedDescription
        }
    }
}
