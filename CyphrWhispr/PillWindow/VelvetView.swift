import SwiftUI
import MetalKit

/// Warm the pipelines off the main actor. Classic remains usable on a Mac
/// without Metal or if the signed shader resource cannot be loaded.
@MainActor
final class VelvetStore: ObservableObject {
    static let shared = VelvetStore()
    @Published private(set) var pipelines: VelvetPipelines?
    @Published private(set) var unavailable = false

    private init() {
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                try? VelvetPipelines()
            }.value
            if let result { pipelines = result }
            else { disable() }
        }
    }

    func disable() {
        pipelines = nil
        unavailable = true
    }
}

struct VelvetView: NSViewRepresentable {
    let pipelines: VelvetPipelines
    let frame: VelvetFrame

    func makeNSView(context: Context) -> VelvetSurface {
        VelvetSurface(pipelines)
    }

    func updateNSView(_ view: VelvetSurface, context: Context) {
        view.input = frame
        view.needsDisplay = true
    }
}

final class VelvetSurface: MTKView {
    var input: VelvetFrame?
    private let renderer: VelvetRenderer?
    private let inFlight = DispatchSemaphore(value: 2)

    init(_ pipelines: VelvetPipelines) {
        renderer = try? VelvetRenderer(pipelines)
        super.init(frame: CGRect(x: 0, y: 0, width: 190, height: 68), device: pipelines.device)
        // The parent timeline is the only display clock. No independent
        // display link should keep running after the panel is dismissed.
        isPaused = true
        enableSetNeedsDisplay = true
        colorPixelFormat = .bgra8Unorm
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        layer?.isOpaque = false
        if renderer == nil {
            Task { @MainActor in VelvetStore.shared.disable() }
        }
    }

    required init(coder: NSCoder) { fatalError("VelvetSurface requires Metal pipelines") }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let input, let renderer, window != nil,
              inFlight.wait(timeout: .now()) == .success else { return }
        guard let command = renderer.gpu.queue.makeCommandBuffer(),
              let drawable = currentDrawable else { inFlight.signal(); return }
        do {
            try renderer.encode(input, to: drawable.texture, on: command)
            command.addCompletedHandler { [inFlight] buffer in
                inFlight.signal()
                if buffer.status == .error {
                    Task { @MainActor in VelvetStore.shared.disable() }
                }
            }
            command.present(drawable)
            command.commit()
        } catch {
            inFlight.signal()
            Task { @MainActor in VelvetStore.shared.disable() }
        }
    }
}
