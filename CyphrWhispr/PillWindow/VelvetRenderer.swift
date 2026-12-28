import Foundation
import CoreGraphics
import CoreText
import Metal

enum VelvetError: Error {
    case unavailable, resource, memory, encoding
}

/// Shared immutable pipeline objects. Each window has its own surface textures
/// so a Settings replay can never affect the live dictation pill.
final class VelvetPipelines: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let boundary, relax, surface, slope: MTLComputePipelineState
    let deposit, composite: MTLRenderPipelineState
    let letters: MTLTexture

    init() throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let commands = gpu.makeCommandQueue()
        else { throw VelvetError.unavailable }
        device = gpu
        queue = commands
        guard let url = Bundle.main.url(forResource: "VelvetFold.metal", withExtension: "txt")
        else { throw VelvetError.resource }
        // Only load the fixed shader inside the signed bundle. Runtime Metal
        // compilation works with Xcode installations without the optional tools.
        let library = try gpu.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
        func function(_ name: String) throws -> MTLFunction {
            guard let fn = library.makeFunction(name: name) else { throw VelvetError.resource }
            return fn
        }
        func compute(_ name: String) throws -> MTLComputePipelineState {
            try gpu.makeComputePipelineState(function: function(name))
        }
        func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat,
                      accumulate: Bool = false) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = try function(vertex)
            descriptor.fragmentFunction = try function(fragment)
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = format
            if accumulate {
                attachment.isBlendingEnabled = true
                attachment.sourceRGBBlendFactor = .one
                attachment.destinationRGBBlendFactor = .one
            }
            return try gpu.makeRenderPipelineState(descriptor: descriptor)
        }
        boundary = try compute("velvetBoundary")
        relax = try compute("velvetRelax")
        surface = try compute("velvetSurface")
        slope = try compute("velvetSlope")
        deposit = try pipeline("velvetRay", "velvetDeposit", .r16Float, accumulate: true)
        composite = try pipeline("velvetTriangle", "velvetComposite", .bgra8Unorm)
        letters = try Self.glyphTexture(gpu)
    }

    /// The split sun, triangle and fixed status word share a distance field.
    /// Draw at 10 samples per point, then sweep in both directions so the
    /// same contour supplies the contact line, normals and cast shadows.
    private static func glyphTexture(_ gpu: MTLDevice) throws -> MTLTexture {
        let w = 1700, h = 480
        var pixels = [UInt8](repeating: 0, count: w * h)
        try pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw VelvetError.memory }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.scaleBy(x: 10, y: 10)
            ctx.saveGState()
            ctx.translateBy(x: 21, y: 48 - 13.2)
            ctx.scaleBy(x: 0.432, y: -0.432)
            ctx.move(to: CGPoint(x: 1, y: 4))
            ctx.addLine(to: CGPoint(x: 48, y: 4))
            ctx.addLine(to: CGPoint(x: 24.5, y: 47))
            ctx.closePath()
            ctx.fillPath()
            for y in [0, 27] {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 50, y: y, width: 46, height: 23))
                ctx.fillEllipse(in: CGRect(x: 50, y: y == 0 ? 0 : 4, width: 46, height: 46))
                ctx.restoreGState()
            }
            ctx.restoreGState()
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Finishing", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 14, nil),
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
            ]))
            ctx.textPosition = CGPoint(x: 111.8 - CTLineGetTypographicBounds(line, nil, nil, nil) / 2,
                                       y: 48 - 28.25)
            CTLineDraw(line, ctx)
        }
        var distance = [Float](repeating: 80, count: pixels.count)
        for i in w..<(pixels.count - w) {
            let inside = pixels[i] >= 128
            if (pixels[i-1] >= 128) != inside || (pixels[i+1] >= 128) != inside ||
               (pixels[i-w] >= 128) != inside || (pixels[i+w] >= 128) != inside {
                distance[i] = 0.5
            }
        }
        for step in [1, -1] {
            let start = step == 1 ? w+1 : distance.count-w-2
            let end = step == 1 ? distance.count-w-1 : w
            for i in stride(from: start, to: end, by: step) {
                let j = i-step*w
                distance[i] = min(distance[i], distance[i-step]+1, distance[j]+1,
                                  distance[j-1]+1.414, distance[j+1]+1.414)
            }
        }
        for i in pixels.indices {
            let sign: Float = pixels[i] >= 128 ? -1 : 1
            pixels[i] = UInt8(clamping: Int((127.5 + sign * distance[i] * 127.5 / 80).rounded()))
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let texture = gpu.makeTexture(descriptor: desc) else { throw VelvetError.memory }
        pixels.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: w)
        }
        return texture
    }
}

final class VelvetRenderer {
    let gpu: VelvetPipelines
    private let mask, water, normals, flux: MTLTexture
    private var front, back: MTLTexture
    private var cold = true
    private let grid = MTLSize(width: 340, height: 96, depth: 1)

    init(_ gpu: VelvetPipelines) throws {
        self.gpu = gpu
        func texture(_ format: MTLPixelFormat, render: Bool = false) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 340, height: 96, mipmapped: false)
            desc.storageMode = .private
            desc.usage = render ? [.shaderRead, .renderTarget] : [.shaderRead, .shaderWrite]
            if format == .r32Float { desc.usage.insert(.renderTarget) }
            guard let t = gpu.device.makeTexture(descriptor: desc) else { throw VelvetError.memory }
            return t
        }
        mask = try texture(.rgba16Float)
        front = try texture(.r32Float)
        back = try texture(.r32Float)
        water = try texture(.rgba16Float)
        normals = try texture(.rgba16Float)
        flux = try texture(.r16Float, render: true)
    }

    private func renderPass(_ buffer: MTLCommandBuffer, _ target: MTLTexture) throws -> MTLRenderCommandEncoder {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = target
        color.loadAction = .clear
        color.storeAction = .store
        color.clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw VelvetError.encoding }
        return encoder
    }

    /// The caller presents and commits. All passes run in order on one queue.
    func encode(_ input: VelvetFrame, to target: MTLTexture, on command: MTLCommandBuffer) throws {
        var frame = input
        let pitch = 190 / Float(target.width)
        frame.state.z = 0.54 * pitch
        frame.state.w = pitch
        let length = MemoryLayout<VelvetFrame>.stride
        if cold { try renderPass(command, front).endEncoding() }
        guard let compute = command.makeComputeCommandEncoder() else { throw VelvetError.encoding }
        compute.setBytes(&frame, length: length, index: 0)
        let group = MTLSize(width: 16, height: 8, depth: 1)
        func run(_ kernel: MTLComputePipelineState, _ a: MTLTexture, _ b: MTLTexture, _ c: MTLTexture? = nil) {
            compute.setComputePipelineState(kernel)
            compute.setTexture(a, index: 0)
            compute.setTexture(b, index: 1)
            compute.setTexture(c, index: 2)
            compute.dispatchThreads(grid, threadsPerThreadgroup: group)
        }
        run(gpu.boundary, gpu.letters, mask)
        // Warm-start from the preceding solution. The recording path never
        // waits for a GPU readback, including on the initial solve.
        for _ in 0..<(cold ? 200 : 12) {
            run(gpu.relax, front, mask, back)
            swap(&front, &back)
        }
        run(gpu.surface, front, mask, water)
        run(gpu.slope, water, normals)
        compute.endEncoding()

        let light = try renderPass(command, flux)
        light.setRenderPipelineState(gpu.deposit)
        light.setVertexTexture(normals, index: 0)
        light.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 680 * 192)
        light.endEncoding()

        let output = try renderPass(command, target)
        output.setRenderPipelineState(gpu.composite)
        output.setFragmentTexture(gpu.letters, index: 0)
        output.setFragmentTexture(normals, index: 1)
        output.setFragmentTexture(flux, index: 2)
        output.setFragmentBytes(&frame, length: length, index: 0)
        output.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        output.endEncoding()
        cold = false
    }
}
