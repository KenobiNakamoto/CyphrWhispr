import Foundation

/// Saved full transcripts of completed file transcriptions, keyed by the
/// recents entry's UUID.
///
/// This is what makes "Reopen" instant: a finished transcript is saved the
/// moment it lands, so reopening it later loads the saved text rather than
/// decoding and re-running the whole audio through Whisper.
/// `RecentTranscriptionsStore` owns the lifecycle — it saves when it records
/// a `.done` entry and deletes whenever that entry is dropped (overflow past
/// the 10-entry cap, single remove, or Clear all).
///
/// **Privacy:** transcripts are stored only inside the encrypted History
/// vault (`HistoryService`). With History off nothing is saved, and Reopen
/// falls back to transcribing the source file again. Older builds wrote
/// plain JSON regardless of History; `HistoryService` imports those files
/// into the vault (see `AppSupportPaths.legacyTranscriptsRoot`).
///
/// Every operation is best-effort: a transcript failing to save must never
/// break the transcription itself or the recents UI.
@MainActor
enum TranscriptArchive {

    /// Save `transcript` under `id`. Replaces any earlier save for the same id
    /// (e.g. a re-transcribe of the same recents slot at a new language).
    /// No-op while History is off.
    static func save(_ transcript: FileTranscript, id: UUID) {
        guard let data = try? JSONEncoder().encode(transcript) else { return }
        HistoryService.shared.saveFileTranscript(data, id: id)
    }

    /// The saved transcript for `id`, or `nil` if none exists (History off,
    /// a failed transcription, or an entry recorded while History was off).
    static func load(id: UUID) async -> FileTranscript? {
        guard let data = await HistoryService.shared.loadFileTranscript(id: id) else { return nil }
        return try? JSONDecoder().decode(FileTranscript.self, from: data)
    }

    /// Remove the saved transcript for `id`. No-op if it doesn't exist.
    static func delete(id: UUID) {
        HistoryService.shared.deleteFileTranscript(id: id)
    }
}
