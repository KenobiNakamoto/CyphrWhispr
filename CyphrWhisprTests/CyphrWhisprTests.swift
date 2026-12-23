import XCTest
import AVFoundation
@testable import CyphrWhispr

final class CyphrWhisprTests: XCTestCase {
    func testMicrophoneConversionTracksDeviceFormatChanges() throws {
        let converter = MicrophoneSampleConverter()
        // Reproduce the observed 44.1 -> 48 kHz switch, then a stereo route
        // and a return to the original device. No microphone access needed.
        for (rate, channels): (Double, AVAudioChannelCount) in [
            (44_100, 1), (48_000, 1), (48_000, 2), (44_100, 1)
        ] {
            let format = try XCTUnwrap(AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate,
                channels: channels, interleaved: false
            ))
            let count = AVAudioFrameCount(rate / 10)
            let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
            input.frameLength = count
            for channel in 0..<Int(channels) {
                for frame in 0..<Int(count) {
                    input.floatChannelData![channel][frame] = Float(sin(2 * Double.pi * 440 * Double(frame) / rate)) * 0.25
                }
            }
            let output = try XCTUnwrap(converter.convert(input))
            XCTAssertEqual(output.format.sampleRate, 16_000)
            XCTAssertEqual(output.format.channelCount, 1)
            // A new resampler retains some initial frames for its filter.
            // Check duration on the next buffer after that priming delay.
            XCTAssertGreaterThan(output.frameLength, 0)
            XCTAssertLessThanOrEqual(output.frameLength, 1_616)
            let samples = UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))
            XCTAssertTrue(samples.allSatisfy { $0.isFinite })
            let rms = sqrt(samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count))
            XCTAssertGreaterThan(rms, 0.1, "Converted microphone signal must not become silence")
            let steadyOutput = try XCTUnwrap(converter.convert(input))
            XCTAssertEqual(Double(steadyOutput.frameLength), 1_600, accuracy: 16)
        }
    }

    func testRingBufferRoundTrip() {
        let buffer = AudioRingBuffer(capacity: 8)
        let samples: [Float] = [1, 2, 3, 4, 5]
        samples.withUnsafeBufferPointer { ptr in
            buffer.write(ptr.baseAddress!, count: samples.count)
        }
        XCTAssertEqual(buffer.readAll(), samples)
        XCTAssertEqual(buffer.readAll(), [])
    }

    func testClipboardRestorePreservesNewUserCopy() {
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let snapshot = PasteboardSnapshot.capture(from: board)
        PasteboardSnapshot.writeTranscription("dictated", to: board)
        board.clearContents()
        board.setString("user copied this", forType: .string)
        snapshot.restore(to: board)
        XCTAssertEqual(board.string(forType: .string), "user copied this")
    }

    func testClipboardRestoreAfterOwnedTranscription() {
        let board = NSPasteboard(name: .init(UUID().uuidString))
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let snapshot = PasteboardSnapshot.capture(from: board)
        PasteboardSnapshot.writeTranscription("dictated", to: board)
        snapshot.restore(to: board)
        XCTAssertEqual(board.string(forType: .string), "original")
    }

    func testCancelledStreamRejectsLateAudio() async throws {
        let backend = WhisperKitBackend()
        let stream = await backend.startStream()
        await backend.cancelStream()
        await backend.append(samples: [1, 2, 3])
        var iterator = stream.makeAsyncIterator()
        let result = await iterator.next()
        XCTAssertNil(result)
    }

    func testRingBufferOverflowDropsOldest() {
        let buffer = AudioRingBuffer(capacity: 4)
        let samples: [Float] = [1, 2, 3, 4, 5, 6]
        samples.withUnsafeBufferPointer { ptr in
            buffer.write(ptr.baseAddress!, count: samples.count)
        }
        let read = buffer.readAll()
        XCTAssertEqual(read, [3, 4, 5, 6])
    }

    func testRingBufferWrapAcrossWritesAndDrain() {
        let buffer = AudioRingBuffer(capacity: 4)
        for samples: [Float] in [[1, 2, 3], [4, 5, 6]] {
            samples.withUnsafeBufferPointer { buffer.write($0.baseAddress!, count: $0.count) }
        }
        XCTAssertEqual(buffer.readAll(), [3, 4, 5, 6])
        XCTAssertEqual(buffer.readAll(), [])
        let next: [Float] = [7, 8, 9, 10]
        next.withUnsafeBufferPointer { buffer.write($0.baseAddress!, count: $0.count) }
        XCTAssertEqual(buffer.readAll(), next)
        next.withUnsafeBufferPointer { buffer.write($0.baseAddress!, count: $0.count) }
        buffer.reset()
        XCTAssertEqual(buffer.readAll(), [])
    }

    func testRingBufferOversizedWriteAfterExistingSamples() {
        let buffer = AudioRingBuffer(capacity: 4)
        for samples: [Float] in [[1, 2], [3, 4, 5, 6, 7, 8]] {
            samples.withUnsafeBufferPointer { buffer.write($0.baseAddress!, count: $0.count) }
        }
        XCTAssertEqual(buffer.readAll(), [5, 6, 7, 8])
    }

    @MainActor
    func testActiveModelChange_postsNotification() async {
        let store = PreferencesStore.shared
        let initial = store.activeModelID
        // Defer the restore so cleanup runs even if the expectation times out
        // or a later assertion crashes — `PreferencesStore.shared` is a
        // process-wide singleton backed by UserDefaults, so a leaked value
        // would persist across test runs and pollute the developer's prefs.
        defer { store.activeModelID = initial }

        let other = (initial == "openai_whisper-small.en")
            ? "openai_whisper-tiny.en"
            : "openai_whisper-small.en"

        let exp = expectation(forNotification: .activeModelDidChange,
                              object: store,
                              handler: nil)

        store.activeModelID = other
        await fulfillment(of: [exp], timeout: 1.0)
    }

    @MainActor
    func testPlaySpawn_progressesFromZeroToArmed() async {
        let vm = PillViewModel()
        XCTAssertEqual(vm.phase, .idle)

        // Use a short duration so the test runs quickly. The implementation
        // is duration-agnostic — same logic, faster wall-clock.
        await vm.playSpawn(duration: 0.20)

        XCTAssertEqual(vm.phase, .armed,
                       "spawn should complete by setting phase to .armed")
    }

    @MainActor
    func testCancelSpawn_stopsTimeline_keepsLastPhase() async {
        let vm = PillViewModel()
        let task = Task { await vm.playSpawn(duration: 1.0) }

        // Let the spawn run for a slice, then cancel.
        try? await Task.sleep(nanoseconds: 100_000_000)  // 100ms
        vm.cancelSpawn()
        await task.value

        // Phase should still be .spawning(...) — cancel does NOT advance to .armed.
        if case .spawning = vm.phase {
            // pass
        } else {
            XCTFail("after cancellation, phase should still be .spawning, got \(vm.phase)")
        }
    }

    @MainActor
    func testPillController_opensArmedOnRepeatedShows() async {
        let controller = PillWindowController()

        // Ordinary dictation opens armed; installation has its own entry point.
        controller.show()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(controller.viewModelForTesting.phase, .armed)

        // Cancel + hide
        controller.hide()
        try? await Task.sleep(nanoseconds: 100_000_000)

        // Second show — should be instant .armed.
        controller.show()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(controller.viewModelForTesting.phase, .armed,
                       "second show() in same session must skip the spawn")

        controller.hide()
    }

    @MainActor
    func testPillController_staysArmedAfterModelChange() async {
        let controller = PillWindowController()

        controller.show()  // burns the first spawn
        try? await Task.sleep(nanoseconds: 50_000_000)
        controller.hide()
        try? await Task.sleep(nanoseconds: 100_000_000)

        // Simulate the user changing the active model in Settings.
        // Must post with PreferencesStore.shared as the object since the
        // controller scopes its observer to that specific sender.
        NotificationCenter.default.post(name: .activeModelDidChange,
                                        object: PreferencesStore.shared)
        try? await Task.sleep(nanoseconds: 50_000_000)  // let observer fire

        controller.show()
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(controller.viewModelForTesting.phase, .armed,
                       "model changes must not replay the first-install animation")
        controller.hide()
    }

    @MainActor
    func testPillController_firesOnSpawnCompleteOnInstantPath() async {
        let controller = PillWindowController()

        // Burn the first show (cinematic spawn) and hide so the next show()
        // takes the instant path.
        controller.show()
        try? await Task.sleep(nanoseconds: 50_000_000)
        controller.hide()
        try? await Task.sleep(nanoseconds: 100_000_000)

        // Wire the callback now (after the cinematic spawn has finished or
        // been cancelled, so we don't catch its callback by accident).
        var fired = false
        controller.onSpawnComplete = { fired = true }

        // Instant-path show should fire onSpawnComplete async (matching
        // the cinematic path's async dispatch).
        controller.show()
        try? await Task.sleep(nanoseconds: 100_000_000)  // give the Task a tick

        XCTAssertTrue(fired, "instant path must fire onSpawnComplete")
        controller.hide()
    }

    @MainActor
    func testPlayInstallSpawn_progressesFromZeroToCompiling() async {
        let vm = PillViewModel()
        let didFinish = await vm.playInstallSpawn(duration: 0.05)
        XCTAssertTrue(didFinish)
        if case .installCompiling(let p) = vm.phase {
            XCTAssertEqual(p, 0, accuracy: 0.001)
        } else {
            XCTFail("Expected .installCompiling(0), got \(vm.phase)")
        }
    }

    @MainActor
    func testSetInstallProgress_updatesWhenInCompilingPhase() {
        let vm = PillViewModel()
        vm.phase = .installCompiling(progress: 0)
        vm.setInstallProgress(0.42)
        if case .installCompiling(let p) = vm.phase {
            XCTAssertEqual(p, 0.42, accuracy: 0.001)
        } else {
            XCTFail("Expected .installCompiling(0.42), got \(vm.phase)")
        }
    }

    @MainActor
    func testSetInstallProgress_clampsToZeroOne() {
        let vm = PillViewModel()
        vm.phase = .installCompiling(progress: 0)
        vm.setInstallProgress(1.5)
        if case .installCompiling(let p) = vm.phase {
            XCTAssertEqual(p, 1.0, accuracy: 0.001)
        } else { XCTFail() }
        vm.setInstallProgress(-0.5)
        if case .installCompiling(let p) = vm.phase {
            XCTAssertEqual(p, 0.0, accuracy: 0.001)
        } else { XCTFail() }
    }

    @MainActor
    func testSetInstallProgress_isNoOpOutsideCompilingPhase() {
        let vm = PillViewModel()
        vm.phase = .idle
        vm.setInstallProgress(0.5)
        XCTAssertEqual(vm.phase, .idle)
    }

    @MainActor
    func testPlayInstallOutro_progressesToArmed() async {
        let vm = PillViewModel()
        vm.phase = .installCompiling(progress: 1.0)
        let didFinish = await vm.playInstallOutro(duration: 0.05)
        XCTAssertTrue(didFinish)
        XCTAssertEqual(vm.phase, .armed)
    }

    @MainActor
    func testCancelInstall_returnsFalseFromInflightSpawn() async {
        let vm = PillViewModel()
        let task = Task { await vm.playInstallSpawn(duration: 1.0) }
        try? await Task.sleep(nanoseconds: 30_000_000)  // 30ms in
        vm.cancelInstall()
        let didFinish = await task.value
        XCTAssertFalse(didFinish)
    }
}

final class PillMotionTests: XCTestCase {
    func testEnvelopeRetargetingDoesNotJump() {
        var meter = SpeechEnvelope()
        meter.receive(1, at: 0)
        let loud = meter.value(at: 0.1)
        XCTAssertGreaterThan(loud, 0.8)
        meter.receive(0, at: 0.1)
        XCTAssertEqual(meter.value(at: 0.1), loud, accuracy: 1e-8)
        let pause = meter.value(at: 0.3)
        XCTAssertGreaterThan(pause, 0.2)
        XCTAssertLessThan(pause, loud)
        meter.receive(0.7, at: 0.3)
        XCTAssertEqual(meter.value(at: 0.3), pause, accuracy: 1e-8)
        meter.receive(0.04, at: 0.45)
        XCTAssertLessThan(meter.value(at: 1.3), 0.005)
    }

    func testEnvelopeIndependentOfBufferFrequency() {
        var frequent = SpeechEnvelope()
        var sparse = SpeechEnvelope()
        sparse.receive(0.8, at: 0)
        for i in 0..<90 {
            frequent.receive(0.8, at: Double(i) / 100)
        }
        XCTAssertEqual(frequent.value(at: 1), sparse.value(at: 1), accuracy: 1e-8)
    }

    func testFinishingAcknowledgesStopThenPulsesMoreSoftly() {
        let start = PillMotion.Finishing(elapsed: 0, reduceMotion: false)
        XCTAssertEqual(start.progress, 0)
        XCTAssertEqual(start.pulse, 0)
        let first = PillMotion.Finishing(elapsed: 0.22, reduceMotion: false)
        XCTAssertEqual(first.progress, 1)
        XCTAssertEqual(first.pulse, 1, accuracy: 1e-8)
        let next = PillMotion.Finishing(elapsed: 0.90, reduceMotion: false)
        XCTAssertGreaterThan(next.pulse, 0)
        XCTAssertLessThan(next.pulse, first.pulse)
        for t in [0.0, 0.22, 0.9, 8.0] {
            let steady = PillMotion.Finishing(elapsed: t, reduceMotion: true)
            XCTAssertEqual(steady.progress, 1)
            XCTAssertEqual(steady.pulse, 0)
        }
    }

    func testOpeningAndBarGeometry() {
        XCTAssertEqual(PillMotion.reveal(after: 0), 0)
        XCTAssertEqual(PillMotion.reveal(after: 0.26), 1)
        for frame in 0...120 {
            let time = Double(frame) / 60
            for i in PillMotion.resting.indices {
                for level in [0.0, 0.5, 1] {
                    let h = PillMotion.height(i, level: level, time: time, reduceMotion: false)
                    XCTAssertTrue((3...38).contains(h))
                }
                let quiet = PillMotion.height(i, level: 0, time: time, reduceMotion: true)
                XCTAssertEqual(quiet, PillMotion.resting[i])
            }
        }
    }

    @MainActor func testResizeKeepsSavedAnchor() {
        let saved = NSPoint(x: -382, y: 242)
        for size in PreferencesStore.PillSize.allCases {
            let bounds = size.panelSize
            let origin = PillWindowController.panelOrigin(saved, size: bounds)
            XCTAssertEqual(origin.x + bounds.width / 2, saved.x + 121, accuracy: 0.001)
            XCTAssertEqual(origin.y + 48 * size.scale, saved.y + 48, accuracy: 0.001)
            let recovered = PillWindowController.standardOrigin(origin, size: bounds)
            XCTAssertEqual(recovered.x, saved.x, accuracy: 0.001)
            XCTAssertEqual(recovered.y, saved.y, accuracy: 0.001)
        }
    }

    @MainActor func testRapidReopenSurvivesEarlierFade() async throws {
        let controller = PillWindowController()
        controller.show()
        controller.hide()
        controller.show()
        defer { controller.hide() }
        try await Task.sleep(for: .milliseconds(350))
        controller.updateLevel(0.9)
        XCTAssertEqual(controller.viewModelForTesting.phase, .listening)
        controller.setPhase(.processing)
        controller.updateLevel(0)
        XCTAssertEqual(controller.viewModelForTesting.phase, .processing)
    }
}

import AppKit
final class SettingsMenuTests: XCTestCase {
    @MainActor func testSettingsFrameFollowsTheChosenDisplay() {
        let screen = NSRect(x: -1600, y: 30, width: 1600, height: 900)
        let saved = NSRect(x: -1400, y: 80, width: 960, height: 720)
        XCTAssertEqual(SettingsWindowController.visibleFrame(for: saved, on: screen), saved)
        let missing = saved.offsetBy(dx: 2000, dy: 0)
        let centered = SettingsWindowController.visibleFrame(for: missing, on: screen)
        XCTAssertEqual(centered.midX, screen.midX)
        XCTAssertEqual(centered.midY, screen.midY)
        let clipped = saved.offsetBy(dx: -450, dy: 350)
        XCTAssertTrue(screen.contains(SettingsWindowController.visibleFrame(for: clipped, on: screen)))
        let oversized = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(SettingsWindowController.visibleFrame(for: oversized, on: screen), screen)
    }

    @MainActor func testSettingsCommandRestoresWindow() async throws {
        let controller = StatusItemController()
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = controller
        func openSettings() async throws -> NSWindow {
            controller.menuNeedsUpdate(menu)
            let item = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "," })
            XCTAssertTrue(item.isEnabled)
            XCTAssertTrue(item.target === controller)
            menu.performActionForItem(at: menu.index(of: item))
            try await Task.sleep(for: .milliseconds(300))
            return try XCTUnwrap(NSApp.windows.first { $0.title == "CyphrWhispr — Settings" })
        }
        let window = try await openSettings()
        defer { window.close() }
        XCTAssertTrue(window.isVisible)
        window.close()
        let reopened = try await openSettings()
        XCTAssertTrue(reopened === window)
        XCTAssertTrue(reopened.isVisible)
        XCTAssertEqual(NSApp.windows.filter { $0.title == window.title && $0.isVisible }.count, 1)
        window.miniaturize(nil)
        try await Task.sleep(for: .milliseconds(450))
        _ = try await openSettings()
        XCTAssertFalse(window.isMiniaturized)
        XCTAssertTrue(window.isVisible)
        let oldFrame = window.frame
        defer { window.setFrame(oldFrame, display: false) }
        window.orderOut(nil)
        window.setFrameOrigin(NSPoint(x: -100000, y: -100000))
        _ = try await openSettings()
        XCTAssertTrue(NSScreen.screens.contains { $0.visibleFrame.intersects(window.frame) })
        XCTAssertTrue(window.collectionBehavior.contains(.moveToActiveSpace))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))
    }
}

final class DictationAudioTests: XCTestCase {
    func testSilentAndNoisyBuffersDoNotReachWhisper() {
        let silence = [Float](repeating: 0, count: 48_000)
        XCTAssertTrue(DictationAudio.forDecoding([]).isEmpty)
        XCTAssertTrue(DictationAudio.forDecoding(silence).isEmpty)
        XCTAssertTrue(DictationAudio.forDecoding([Float](repeating: 0.002, count: 16_000)).isEmpty)
        var click = silence
        click[click.count - 300] = 0.9
        XCTAssertTrue(DictationAudio.forDecoding(click).isEmpty)
    }

    func testQuietSpeechAndMidPhrasePauseStayInPlace() {
        let silence = [Float](repeating: 0, count: 16_000)
        let soft = [Float](repeating: 0.0003, count: 960) + [Float](repeating: 0.0015, count: 2240)
        let spoken = silence + soft + silence + soft
        XCTAssertEqual(DictationAudio.forDecoding(spoken), spoken)
        let trimmed = DictationAudio.forDecoding(spoken + silence)
        XCTAssertEqual(trimmed, spoken + silence.prefix(4800))
    }

    func testSpeechNextToReleaseClick() {
        let voice = [Float](repeating: 0.05, count: 8000)
        var samples = voice + [Float](repeating: 0, count: 40_000)
        samples[47_960] = 0.9
        XCTAssertEqual(DictationAudio.forDecoding(samples).count, 17_600)
        XCTAssertEqual(DictationAudio.forDecoding(voice), voice)
        let short = DictationAudio.forDecoding(voice, final: true)
        XCTAssertGreaterThan(short.count, 16_000)
        XCTAssertEqual(Array(short.prefix(voice.count)), voice)
        XCTAssertTrue(DictationAudio.forDecoding([Float](repeating: 0, count: 8000), final: true).isEmpty)
        let fan = [Float](repeating: 0.002, count: 48_000)
        XCTAssertTrue(DictationAudio.forDecoding([Float](repeating: 0, count: 8000) + fan).isEmpty)
    }

    func testFinalConsonantIsNotTranscribedTwice() {
        // The synthetic sentence ends at 2.46 s. Its segment ends at 2.42 s.
        let end = 38_719
        let decoded = 44_160
        let captured = 138_732
        XCTAssertEqual(DictationAudio.committedCount(timestamp: end, decoded: decoded,
                       captured: captured, hasLiveSegments: false), decoded)
        XCTAssertEqual(DictationAudio.committedCount(timestamp: end, decoded: decoded,
                       captured: captured, hasLiveSegments: true), end)
        XCTAssertEqual(DictationAudio.committedCount(timestamp: end, decoded: decoded,
                       captured: decoded, hasLiveSegments: false), end)
        XCTAssertEqual(DictationAudio.committedCount(timestamp: end, decoded: decoded + 16_000,
                       captured: captured, hasLiveSegments: false), end)
        XCTAssertEqual(DictationAudio.committedCount(timestamp: captured + 1, decoded: decoded,
                       captured: captured, hasLiveSegments: false), decoded)
    }

    func testSpokenThanksIsNeverBlacklisted() {
        XCTAssertEqual(TranscriptSanitizer.clean("Thank you."), "Thank you.")
        XCTAssertEqual(TranscriptSanitizer.clean("All done. Thank you!"), "All done. Thank you!")
    }
}
