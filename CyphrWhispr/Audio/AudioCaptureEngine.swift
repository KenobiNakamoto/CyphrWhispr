import Foundation
import AVFoundation
import Accelerate

enum AudioCaptureError: Error, LocalizedError {
    case permissionDenied
    case engineFailedToStart(Error)
    case permissionPending

    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "Enable Microphone access for CyphrWhispr in System Settings → Privacy & Security."
        case .permissionPending: return "Allow microphone access, then press the dictation shortcut again."
        case .engineFailedToStart(let error): return error.localizedDescription
        }
    }
}

final class AudioCaptureEngine {
    /// Whisper expects 16kHz mono float32.
    static let targetSampleRate: Double = 16_000

    /// Buffer up to ~30 seconds of audio (16k samples/sec * 30 = 480k floats).
    private let buffer = AudioRingBuffer(capacity: 480_000)

    // A stopped engine can retain the previous device's format. Build a new
    // graph for each recording so a 44.1/48 kHz route change cannot leave a
    // stale input-node output format attached to the next microphone tap.
    private var engine: AVAudioEngine?
    private var captureID = UUID()

    /// Called on the main thread with a perceptual speech level (0...1) for waveform UI.
    var onLevel: ((Float) -> Void)?

    /// Called on the main thread with each new chunk of 16kHz mono Float32 samples
    /// captured from the microphone.
    var onSamples: (([Float]) -> Void)?

    func start() throws {
        let authorization = AVCaptureDevice.authorizationStatus(for: .audio)
        guard authorization != .denied, authorization != .restricted else {
            throw AudioCaptureError.permissionDenied
        }

        // Async permission ask if needed — first call returns notDetermined.
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            throw AudioCaptureError.permissionPending
        }

        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)

        // Disconnected or unavailable inputs can report a zero-rate format.
        // Installing a tap with it raises an AVAudioEngine assertion.
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioCaptureError.engineFailedToStart(NSError(
                domain: "CyphrWhispr.Audio", code: -2,
                userInfo: [NSLocalizedDescriptionKey: "No usable microphone input. Select an available input in System Settings → Sound."]
            ))
        }

        let conversion = MicrophoneSampleConverter()
        let session = captureID
        buffer.reset()
        // nil lets AVAudioEngine choose the current native format. Supplying
        // a cached format raises an Objective-C exception on a mismatch;
        // Swift's do/catch cannot recover from that exception.
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] pcm, _ in
            guard let converted = conversion.convert(pcm) else { return }
            self?.handle(pcm: converted, captureID: session)
        }

        self.engine = engine
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw AudioCaptureError.engineFailedToStart(error)
        }
    }

    func stop() {
        captureID = UUID()
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        self.engine = nil
    }

    /// Returns and clears the buffer of float32 samples accumulated so far.
    func drainSamples() -> [Float] {
        buffer.readAll()
    }

    private func handle(pcm: AVAudioPCMBuffer, captureID: UUID) {
        guard let channelData = pcm.floatChannelData?[0] else { return }
        let frameCount = Int(pcm.frameLength)
        guard frameCount > 0 else { return }

        buffer.write(channelData, count: frameCount)

        let samples = Array(UnsafeBufferPointer(start: channelData, count: frameCount))
        var rms: Float = 0
        vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(frameCount))
        var peak: Float = 0
        vDSP_maxmgv(channelData, 1, &peak, vDSP_Length(frameCount))
        // Meter only: leave the samples sent to Whisper completely unchanged.
        // Linear RMS barely moves for quiet speech. A dB range makes ordinary
        // speech visible; a limited peak contribution catches short consonants
        // without letting a single click dominate the whole display.
        let amplitude = max(rms, min(peak * 0.35, rms * 2))
        let decibels = 20 * log10(max(amplitude, 0.000_001))
        let level = min(1, max(0, (decibels + 54) / 36))

        DispatchQueue.main.async { [weak self] in
            guard let self, self.captureID == captureID else { return }
            self.onLevel?(level)
            self.onSamples?(samples)
        }
    }
}

/// Owned by one microphone tap and used only on its audio callback queue.
/// Build the converter from delivered buffers, not a pre-start format query.
final class MicrophoneSampleConverter {
    private let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: AudioCaptureEngine.targetSampleRate,
        channels: 1,
        interleaved: false
    )!
    private var converter: AVAudioConverter?

    func convert(_ pcm: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard pcm.frameLength > 0, pcm.format.sampleRate > 0,
              pcm.format.channelCount > 0 else { return nil }
        if converter?.inputFormat != pcm.format {
            converter = AVAudioConverter(from: pcm.format, to: target)
        }
        guard let converter else { return nil }

        let ratio = target.sampleRate / pcm.format.sampleRate
        let outCapacity = AVAudioFrameCount(Double(pcm.frameLength) * ratio + 16)
        guard let out = AVAudioPCMBuffer(
            pcmFormat: target,
            frameCapacity: outCapacity
        ) else { return nil }

        var error: NSError?
        var didProvide = false
        let status = converter.convert(to: out, error: &error) { _, status in
            if didProvide {
                status.pointee = .noDataNow
                return nil
            }
            didProvide = true
            status.pointee = .haveData
            return pcm
        }

        guard status != .error, error == nil, out.frameLength > 0 else { return nil }
        return out
    }
}
