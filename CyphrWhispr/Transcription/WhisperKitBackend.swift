import Accelerate
import Foundation
import WhisperKit

enum WhisperBackendError: Error, LocalizedError {
    case notWarmedUp
    case modelLoadFailed(Error)

    var errorDescription: String? {
        switch self {
        case .notWarmedUp:
            return "Whisper model has not been loaded yet."
        case .modelLoadFailed(let error):
            return "Failed to load Whisper model: \(error.localizedDescription)"
        }
    }
}

/// Streams partial transcripts as audio is appended, then commits a final transcript on `finishStream`.
///
/// True token-level streaming in WhisperKit requires `AudioStreamTranscriber` which manages its own
/// microphone capture — that conflicts with our `AudioCaptureEngine`. Instead, we run periodic
/// re-transcriptions of a sliding window (~800 ms cadence). After every transcribe, segments that
/// ended sufficiently far in the past are **committed** — their text is locked and their audio is
/// dropped from the buffer, so subsequent partials only re-transcribe the still-uncommitted tail.
/// This bounds three things that would otherwise grow without limit during a long dictation:
///
///  1. **Per-partial transcribe time** — always proportional to the tail window, not the whole session
///  2. **finishStream cost** — finalize is cheap because most of the audio is already committed
///  3. **Live revisions** — Whisper can only revise the still-uncommitted tail, so the user no
///     longer sees mid-session "rewrite the whole transcript" jumps when the model changes its
///     mind about earlier words
actor WhisperKitBackend: WhisperEngine {
    private var modelName: String
    private let partialIntervalNanos: UInt64
    private var pipe: WhisperKit?
    private var loadTask: Task<WhisperKit, Error>?
    private var loadGeneration = UUID()
    private var samples: [Float] = []
    private var continuation: AsyncStream<TranscriptUpdate>.Continuation?
    private var partialTask: Task<Void, Never>?

    /// Locked text from segments that ended early enough to be considered final.
    /// Their audio has been dropped from `samples`, so partials only ever
    /// re-transcribe the remaining tail. Reset on `startStream` and consumed by
    /// `finishStream`.
    private var streamID = UUID()
    private var streamOpen = false

    private var committedText: String = ""

    // MARK: - Language preference

    /// User's persisted language preference: a Whisper language code
    /// (`"en"`, `"es"`, …) or the auto sentinel
    /// (`TranscriptionLanguageMode.autoCode`). Updated via `setLanguageCode(_:)`
    /// — effective on the next `startStream()`. Defaults to English so a
    /// brand-new install with the bundled `.en` model behaves identically
    /// to before this feature shipped.
    private var requestedLanguageCode: String = "en"
    private var sessionLanguageCode: String = "en"

    /// Once the auto-detect path runs against a stream's first transcribe,
    /// we lock the detected code here for the rest of the session — every
    /// subsequent partial reuses it. Cleared on each `startStream()` so the
    /// next session re-detects from scratch. `nil` means "haven't detected
    /// yet" (or we're not in auto mode — in which case `requestedLanguageCode`
    /// is the source of truth and this stays nil).
    ///
    /// In `autoDetectPerPhrase` mode this gets reset to nil after every
    /// commit boundary, so the next transcribe re-runs LID. That's how
    /// phrase-level code-switching is enabled: "Hola. [pause] Hello."
    /// commits the Spanish segment, clears the lock, re-detects English
    /// on the next transcribe, locks English until the next commit.
    private var sessionLockedLanguage: String?

    /// Optional UI callback for download progress. Stored as a plain
    /// `@Sendable` closure that internally hops to the main actor — that
    /// way the protocol's `@MainActor` contract is honoured even though
    /// WhisperKit's progress callback fires from a URLSession background
    /// thread. Set via `setDownloadProgressHandler(_:)` once at app start;
    /// nil means "no UI listening, just download silently".
    private var downloadProgressHandler: (@Sendable (Double) -> Void)?

    /// Audio is captured at 16 kHz mono Float32 by `AudioCaptureEngine`.
    private static let sampleRateHz: TimeInterval = 16_000

    /// Once the buffer holds more than this much audio, segments older than
    /// `commitTailWindowSec` get committed. Below this threshold we keep
    /// everything live (no point committing on a tiny buffer).
    private static let commitMinBufferSec: TimeInterval = 6.0

    /// Trailing window of audio that stays "live" — Whisper can still revise
    /// these segments on subsequent partials. 2 s is enough to absorb the model's
    /// typical revisions (it usually only reconsiders the last word or two as
    /// more context arrives) without making the live-typing feel jumpy.
    private static let commitTailWindowSec: TimeInterval = 2.0

    init(
        modelName: String = "openai_whisper-small.en",
        languageCode: String = "en",
        partialIntervalMillis: Int = 800
    ) {
        self.modelName = modelName
        self.requestedLanguageCode = languageCode
        self.partialIntervalNanos = UInt64(partialIntervalMillis) * 1_000_000
    }

    func warmUp() async throws {
        try await loadModel(named: modelName)
    }

    func loadModel(named id: String) async throws {
        try Task.checkCancellation()
        if id == modelName, pipe != nil { return }
        if id != modelName {
            loadTask?.cancel()
            loadTask = nil
            modelName = id
            pipe = nil
        }
        if loadTask == nil {
            streamID = UUID()
            streamOpen = false
            let previous = partialTask
            previous?.cancel()
            partialTask = nil
            continuation?.finish()
            continuation = nil
            samples.removeAll(keepingCapacity: false)
            committedText = ""
            loadGeneration = UUID()
            loadTask = Task {
                await previous?.value
                try Task.checkCancellation()
                return try await self.load(modelName: id)
            }
        }
        let generation = loadGeneration
        let task = loadTask!
        do {
            let loaded = try await task.value
            guard generation == loadGeneration, id == modelName else { throw CancellationError() }
            pipe = loaded
            loadTask = nil
            try Task.checkCancellation()
        } catch {
            if generation == loadGeneration { loadTask = nil }
            throw error
        }
    }

    /// Build a WhisperKit pipeline for the given variant. Pulls models into our
    /// own Application Support folder so we (a) survive Caches eviction and
    /// (b) can show the user what's downloaded.
    ///
    /// Two-phase when the variant isn't cached:
    ///   1. **Download** via `WhisperKit.download(...)` with a progress
    ///      callback so the menu-bar pill can render `XX% downloaded` while
    ///      the bytes are coming over the wire. We deliberately do this OUT
    ///      OF BAND from the `WhisperKitConfig` constructor (which CAN
    ///      download but does so silently with no progress surface) because
    ///      "the model is loading" with no feedback is the single most-
    ///      reported UX issue when the first-launch fallback isn't the
    ///      user's pick.
    ///   2. **Open** the just-downloaded folder via a `WhisperKitConfig`
    ///      with `download: false` and `modelFolder` set, so the constructor
    ///      doesn't try to redownload what we just fetched.
    ///
    /// When the variant IS cached, we skip phase 1 entirely and just hand
    /// the path to `WhisperKitConfig` (with `download: false` as a belt-and-
    /// braces guard against accidental re-fetch).
    private func load(modelName: String) async throws -> WhisperKit {
        let localFolder: String
        if AppSupportPaths.isModelDownloaded(modelName) {
            localFolder = AppSupportPaths.modelURL(for: modelName).path
        } else {
            // Snapshot the handler so the closure capture is non-isolated
            // (the actor's stored property can't be read from inside a
            // `@Sendable` closure that escapes us).
            let handler = downloadProgressHandler
            do {
                let downloadedURL = try await WhisperKit.download(
                    variant: modelName,
                    downloadBase: AppSupportPaths.downloadBase,
                    useBackgroundSession: false,
                    from: AppSupportPaths.whisperKitRepo,
                    progressCallback: { progress in
                        // `Progress` itself isn't strictly Sendable; pull
                        // the Double out before crossing actor boundaries.
                        let fraction = progress.fractionCompleted
                        handler?(fraction)
                    }
                )
                localFolder = downloadedURL.path
            } catch {
                throw WhisperBackendError.modelLoadFailed(error)
            }
        }

        do {
            let config = WhisperKitConfig(
                model: modelName,
                downloadBase: AppSupportPaths.downloadBase,
                modelFolder: localFolder,
                verbose: false,
                logLevel: .error,
                prewarm: true,
                load: true,
                // We've already downloaded (or confirmed cached). Forbid
                // the silent path so a misconfigured `modelFolder` can't
                // accidentally trigger a no-progress download here.
                download: false
            )
            try Task.checkCancellation()
            let loaded = try await WhisperKit(config)
            try Task.checkCancellation()
            return loaded
        } catch {
            throw WhisperBackendError.modelLoadFailed(error)
        }
    }

    /// Install (or remove) the progress callback used during model
    /// downloads. The argument is `@MainActor`-isolated for safe UI use;
    /// internally we wrap it in a `@Sendable` closure that hops via a
    /// detached `Task { @MainActor in ... }` because the underlying
    /// WhisperKit progress callback fires from a URLSession background
    /// queue, not the main actor.
    ///
    /// Idempotent — call once at app start to install, or pass `nil` to
    /// detach (we don't currently do the latter, but the contract supports
    /// it).
    func setDownloadProgressHandler(_ handler: (@MainActor @Sendable (Double) -> Void)?) {
        if let handler {
            self.downloadProgressHandler = { fraction in
                // Hop back to main so the UI-isolated handler can run.
                // `Task { @MainActor in ... }` is the cheapest correct way
                // to satisfy the isolation contract without forcing the
                // entire HubApi callback path onto the main thread.
                Task { @MainActor in handler(fraction) }
            }
        } else {
            self.downloadProgressHandler = nil
        }
    }

    /// Update the user's language preference. Effective from the next
    /// `startStream()` call onward — never affects an in-flight stream
    /// (we don't want the language to flip mid-utterance).
    func setLanguageCode(_ code: String) {
        requestedLanguageCode = code
    }

    func cancelStream() {
        streamID = UUID()
        streamOpen = false
        partialTask?.cancel()
        partialTask = nil
        continuation?.finish()
        continuation = nil
        samples.removeAll(keepingCapacity: false)
        committedText = ""
    }

    func startStream() -> AsyncStream<TranscriptUpdate> {
        streamID = UUID()
        streamOpen = true
        sessionLanguageCode = requestedLanguageCode
        partialTask?.cancel()
        partialTask = nil
        continuation?.finish()
        samples.removeAll(keepingCapacity: true)
        committedText = ""
        // Fresh session = fresh language detection. If the user is in auto
        // mode, we'll re-run language ID against the first non-empty
        // transcribe of THIS session and lock it for the rest.
        sessionLockedLanguage = nil

        let (stream, cont) = AsyncStream<TranscriptUpdate>.makeStream()
        continuation = cont

        let interval = partialIntervalNanos
        partialTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                if Task.isCancelled { break }
                await self?.emitPartial()
            }
        }
        return stream
    }

    func append(samples newSamples: [Float]) {
        guard streamOpen else { return }
        samples.append(contentsOf: newSamples)
    }

    // MARK: - Decode options

    /// Build `DecodingOptions` for the current call. Three cases:
    ///
    ///   1. **Forced language** (`sessionLanguageCode != "auto"`): pin
    ///      `language` to the user's choice. `detectLanguage = false` and
    ///      `usePrefillPrompt = true` so Whisper skips the LID head and
    ///      decodes immediately with the language token prefilled.
    ///
    ///   2. **Auto mode, language already locked for this session**
    ///      (`sessionLockedLanguage != nil`): treated identically to forced
    ///      — we ran detection on the first transcribe and committed to a
    ///      language for the rest of the session, so subsequent transcribes
    ///      use that locked code with the prefill fast-path.
    ///
    ///   3. **Auto mode, no lock yet**: this is the first transcribe of the
    ///      session. Set `detectLanguage = true` and `usePrefillPrompt = false`
    ///      so Whisper runs its LID head on the leading audio. After the
    ///      transcribe returns, we'll inspect `result.language` and lock it
    ///      via `lockSessionLanguage(from:)` so subsequent calls take the
    ///      forced path. The "few hundred ms" detection penalty only hits
    ///      this one transcribe.
    private func currentDecodeOptions() -> DecodingOptions {
        let pinned = effectivePinnedLanguage()
        if let pinned {
            return DecodingOptions(
                task: .transcribe,
                language: pinned,
                usePrefillPrompt: true,
                detectLanguage: false,
                skipSpecialTokens: true
            )
        }
        // First-of-session detection pass.
        return DecodingOptions(
            task: .transcribe,
            language: nil,
            usePrefillPrompt: false,
            detectLanguage: true,
            skipSpecialTokens: true
        )
    }

    /// `nil` if we should run language detection on the next transcribe,
    /// otherwise the language code to pin. Both auto modes resolve to the
    /// session-locked code if we've already detected once for the current
    /// phrase. Per-phrase mode just resets the lock more aggressively
    /// (after each commit, in `emitPartial`).
    private func effectivePinnedLanguage() -> String? {
        if Self.isAutoMode(sessionLanguageCode) {
            return sessionLockedLanguage
        }
        return sessionLanguageCode
    }

    /// After an auto-mode detection transcribe returns, capture the language
    /// it picked so subsequent transcribes in the same session use the
    /// faster prefill path. Idempotent — only sets the lock if we're in
    /// auto mode and haven't locked yet.
    private func lockSessionLanguage(from results: [TranscriptionResult]) {
        guard Self.isAutoMode(sessionLanguageCode),
              sessionLockedLanguage == nil else { return }
        // TranscriptionResult.language is the detected code (when LID ran)
        // or the requested language (when prefilled). Take the first
        // non-empty value across the result set.
        if let detected = results.first(where: { !$0.language.isEmpty })?.language {
            sessionLockedLanguage = detected
        }
    }

    /// True for both auto-detect variants — locked-per-session and
    /// per-phrase. Centralised so we never miss one of the two sentinels
    /// when reasoning about whether to invoke language detection.
    private static func isAutoMode(_ code: String) -> Bool {
        code == TranscriptionLanguageMode.autoCode
            || code == TranscriptionLanguageMode.autoPerPhraseCode
    }

    func finishStream() async throws -> String {
        let id = streamID
        streamOpen = false
        let pendingPartial = partialTask
        pendingPartial?.cancel()
        partialTask = nil
        // Cancellation is cooperative. Wait for the current inference to exit
        // before running final inference against the same Core ML pipeline.
        await pendingPartial?.value
        try Task.checkCancellation()
        guard streamID == id else { throw CancellationError() }

        guard let pipe else { throw WhisperBackendError.notWarmedUp }

        let tail = DictationAudio.forDecoding(samples, final: true)
        samples.removeAll(keepingCapacity: true)
        let priorCommitted = committedText
        committedText = ""

        // Empty tail: whatever was committed during streaming IS the full text.
        guard !tail.isEmpty else {
            // CRITICAL: do NOT yield the final via `continuation`. The
            // streamConsumer in AppCoordinator iterates this AsyncStream and
            // would race commitFinalText on `typingQueue` — its typeDiff path
            // uses pasteWithoutRestore (clipboard ⌘V) which races the
            // clipboard restore in finalizeSession. commitFinalText receives
            // the return value here and routes it through `typeUnicode`
            // instead. Just close the stream so the consumer's for-await exits.
            continuation?.finish()
            continuation = nil
            return priorCommitted
        }

        let tailText: String
        do {
            let options = currentDecodeOptions()
            let results = try await pipe.transcribe(audioArray: tail,
                                                    decodeOptions: options)
            // If this was an auto-mode session and we never had time to
            // detect during streaming (very short utterance), the final
            // transcribe IS the detection. Lock from the result so any
            // future session inherits a sensible default? No — we
            // intentionally clear `sessionLockedLanguage` on the next
            // `startStream()`, so the locking here only matters if the
            // result text is the only thing we'd emit. Locking is
            // harmless either way.
            try Task.checkCancellation()
            guard streamID == id else { throw CancellationError() }
            lockSessionLanguage(from: results)
            tailText = Self.combine(results: results)
        } catch {
            guard streamID == id else { throw CancellationError() }
            continuation?.finish()
            continuation = nil
            throw error
        }

        continuation?.finish()
        continuation = nil
        return Self.joinSpaceAware(priorCommitted, tailText)
    }

    private func emitPartial() async {
        guard let pipe else { return }
        guard streamOpen, !samples.isEmpty else { return }
        let capturedCount = samples.count
        let snapshot = DictationAudio.forDecoding(samples)
        guard !snapshot.isEmpty else {
            // Bound long silent stretches, but keep the lead-in to a word
            // that may only have started in the last microphone buffer.
            if samples.count > 8000 { samples.removeFirst(samples.count - 8000) }
            return
        }
        guard snapshot.count > Int(Self.sampleRateHz) else { return }
        do {
            let options = currentDecodeOptions()
            let results = try await pipe.transcribe(audioArray: snapshot,
                                                    decodeOptions: options)
            // A cancelled inference can still return successfully. It must not
            // mutate a finalizing session or publish into a newer stream.
            guard !Task.isCancelled else { return }
            // If we just ran auto-detection, lock the result so subsequent
            // partials use the faster prefilled path. No-op when not in
            // auto mode or when already locked.
            lockSessionLanguage(from: results)
            let allSegments = results.flatMap { $0.segments }

            // Decide which segments are committable — old enough that Whisper
            // shouldn't be reconsidering them. We only commit when the buffer
            // is meaningfully long (avoids over-committing tiny early
            // utterances) and only segments that fully ended before the
            // trailing live window.
            // The quiet time trimmed from inference still counts when deciding
            // whether a segment is old enough to commit.
            let bufferDurationSec = TimeInterval(capturedCount) / Self.sampleRateHz
            var newCommittedSegs: [TranscriptionSegment] = []
            var stillLiveSegs: [TranscriptionSegment] = []
            if bufferDurationSec >= Self.commitMinBufferSec {
                let cutoff = bufferDurationSec - Self.commitTailWindowSec
                var crossedTail = false
                for seg in allSegments {
                    if !crossedTail && Double(seg.end) < cutoff {
                        newCommittedSegs.append(seg)
                    } else {
                        crossedTail = true
                        stillLiveSegs.append(seg)
                    }
                }
            } else {
                stillLiveSegs = allSegments
            }

            // Commit: append the newly-committed segment text and drop the
            // matching audio from the front of `samples`. Note that `samples`
            // may have grown during the awaited transcribe (audio capture is
            // still appending) — we drop based on the snapshot's commit point,
            // which is still a valid prefix of the current array because we
            // only ever append at the tail.
            if let lastCommitted = newCommittedSegs.last {
                // Never consume audio that arrived while inference was running.
                let committedSampleCount = DictationAudio.committedCount(
                    timestamp: Int(Double(lastCommitted.end) * Self.sampleRateHz),
                    decoded: snapshot.count, captured: capturedCount,
                    hasLiveSegments: !stillLiveSegs.isEmpty
                )
                if committedSampleCount > 0 {
                    samples.removeFirst(committedSampleCount)
                }
                let newText = Self.combineSegments(newCommittedSegs)
                if !newText.isEmpty {
                    committedText = Self.joinSpaceAware(committedText, newText)
                }
                // Per-phrase mode: every successful commit ends a "phrase"
                // from the user's POV (the audio for that phrase is dropped
                // from the live buffer). Reset the language lock so the
                // next transcribe re-runs LID and can pick a different
                // language for the next phrase. This is what enables
                // "Hola [pause] Hello [pause] Hallo" to be transcribed
                // each phrase in its own language. The cost: every commit
                // pays the LID penalty on the next transcribe.
                if sessionLanguageCode == TranscriptionLanguageMode.autoPerPhraseCode {
                    sessionLockedLanguage = nil
                }
            }

            let liveText = Self.combineSegments(stillLiveSegs)
            let displayed = Self.joinSpaceAware(committedText, liveText)
            continuation?.yield(TranscriptUpdate(text: displayed, isFinal: false))
        } catch {
            // Best-effort; will retry on next tick or be superseded by the final pass.
        }
    }

    private static func combine(results: [TranscriptionResult]) -> String {
        results
            .map { $0.text }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Join Whisper segment texts into a single normalised string. Each
    /// segment's text is trimmed independently before joining so we don't
    /// pile up double-spaces from segments that have leading/trailing
    /// whitespace.
    private static func combineSegments(_ segs: [TranscriptionSegment]) -> String {
        segs
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Concatenate two text fragments with exactly one space between them.
    /// Used to glue committedText onto live partials and to glue committed
    /// onto the final tail in `finishStream` — handles all the empty-string
    /// edge cases without producing leading or trailing whitespace.
    private static func joinSpaceAware(_ lhs: String, _ rhs: String) -> String {
        if lhs.isEmpty { return rhs }
        if rhs.isEmpty { return lhs }
        return lhs + " " + rhs
    }
}

/// Dictation uses 16 kHz mono PCM. WhisperKit 0.18 reports a constant zero
/// noSpeechProb, so check the audio before both partial and final inference.
/// Keep the original time origin for the segment timestamps used by the
/// streaming commit logic. Never remove a phrase by matching its spelling.
enum DictationAudio {
    private static let frameSize = 320   // 20 ms
    private static let padding = 4800    // 300 ms for soft final consonants

    /// Whisper's final timestamp can fall inside the last consonant. Once
    /// every segment is committed and a quiet tail was trimmed, include up to
    /// 160 ms of timestamp drift and the trailing pad. Otherwise the next
    /// decode treats that sound in isolation as a new utterance.
    static func committedCount(timestamp: Int, decoded: Int, captured: Int,
                               hasLiveSegments: Bool) -> Int {
        let boundary = max(0, min(timestamp, decoded))
        if !hasLiveSegments, boundary > 0, decoded < captured,
           decoded - boundary <= padding + 8 * frameSize {
            return decoded
        }
        return boundary
    }

    static func forDecoding(_ samples: [Float], final: Bool = false) -> [Float] {
        guard samples.count >= 3 * frameSize else { return [] }
        var levels: [Float] = []
        levels.reserveCapacity(samples.count / frameSize)
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for start in stride(from: 0, through: samples.count - frameSize, by: frameSize) {
                var rms: Float = 0
                vDSP_rmsqv(base + start, 1, &rms, vDSP_Length(frameSize))
                levels.append(rms.isFinite ? rms : 0)
            }
        }

        // Quiet rooms and low-gain microphones need a low floor. Use the
        // quieter frames to reject steady background noise, with a ceiling
        // so a clip that starts mid-word cannot set its own threshold too high.
        // Ignore digitally muted frames when estimating room noise. Otherwise
        // a transition from silence to a steady fan looks like speech.
        let audible = levels.filter { $0 > 0.0001 }.sorted()
        guard !audible.isEmpty else { return [] }
        let floor = audible[audible.count / 10]
        let threshold = max(0.0005, min(0.006, floor * 2))
        // Require 60 ms of activity within 100 ms. A single key click at
        // release must not make an otherwise silent tail worth decoding.
        var active = 0
        var lastActiveEnd = 0
        for i in levels.indices {
            if i >= 5 && levels[i - 5] > threshold { active -= 1 }
            if levels[i] > threshold {
                active += 1
                if active >= 3 { lastActiveEnd = (i + 1) * frameSize }
            }
        }
        guard lastActiveEnd > 0 else { return [] }
        // WhisperKit skips inputs of one second or less (windowClipTime).
        // Keep enough context for a short spoken reply, without padding quiet
        // buffers or forcing early, unreliable partials.
        let minimum = 17_600
        let end = max(minimum, lastActiveEnd + padding)
        if final && samples.count < minimum {
            return samples + [Float](repeating: 0, count: minimum - samples.count)
        }
        return end < samples.count ? Array(samples.prefix(end)) : samples
    }
}
