import XCTest
import Metal
@testable import CyphrWhispr

final class VelvetFoldTests: XCTestCase {
    private func sample(_ time: Double, level: Double = 0.6, finish: Double = 0,
                        reduced: Bool = false) -> VelvetFrame {
        VelvetFrame(elapsed: time, firstWave: 0, level: level,
                    finish: finish, pulse: 0.5, reduced: reduced)
    }

    func testApprovedWaveSequenceAndRimClock() {
        let start = sample(0)
        XCTAssertEqual(MemoryLayout<VelvetFrame>.stride, 96)
        XCTAssertEqual(start.seed.x, 0.74216488, accuracy: 1e-6)
        XCTAssertEqual(sample(23 * 4.2 + 1).seed.x, 0.55097578, accuracy: 1e-6)
        var seeds = Set<SIMD4<Float>>()
        for i in 0..<24 {
            let time = Double(i) * 4.2
            let wave = sample(time)
            seeds.insert(wave.seed)
            XCTAssertLessThan(wave.clock.y, -0.65)
            var previous = wave.clock.y
            for tick in 1...209 {
                let frame = sample(time + Double(tick) / 50)
                XCTAssertEqual(frame.seed, wave.seed)
                XCTAssertGreaterThan(frame.clock.y, previous)
                previous = frame.clock.y
            }
            XCTAssertGreaterThan(previous, 1.65)
        }
        XCTAssertEqual(seeds.count, 24)
        XCTAssertEqual(sample(VelvetFrame.period).seed, start.seed)
        let end = sample(VelvetFrame.period - 1e-6)
        XCTAssertEqual((end.clock.z - start.clock.z) / 4.4, 23, accuracy: 0.0001)
    }

    func testMeterRespondsWhileReducedMotionStopsTravel() {
        let a = sample(1, level: 0, reduced: true)
        let b = sample(13, level: 0, reduced: true)
        XCTAssertEqual(a.clock, b.clock)
        XCTAssertEqual(a.low, b.low)
        XCTAssertEqual(a.state.y, 0)
        XCTAssertGreaterThan(sample(1, level: 1, reduced: true).low.w, a.low.w)
        XCTAssertEqual(sample(2, level: 1, finish: 1).clock.w, 0)
    }

    func testMetalOutputChangesFromBarsToFinishing() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("No Metal device") }
        let gpu = try VelvetPipelines()
        let renderer = try VelvetRenderer(gpu)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 380,
                                                            height: 136, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        let image = try XCTUnwrap(gpu.device.makeTexture(descriptor: desc))
        func pixels(_ frame: VelvetFrame) throws -> [UInt8] {
            let cmd = try XCTUnwrap(gpu.queue.makeCommandBuffer())
            try renderer.encode(frame, to: image, on: cmd)
            cmd.commit()
            cmd.waitUntilCompleted()
            XCTAssertEqual(cmd.status, .completed)
            var result = [UInt8](repeating: 0, count: 380 * 136 * 4)
            image.getBytes(&result, bytesPerRow: 380 * 4, from: MTLRegionMake2D(0, 0, 380, 136), mipmapLevel: 0)
            return result
        }
        let live = try pixels(sample(1.9))
        let done = try pixels(sample(1.9, finish: 1))
        XCTAssertEqual(live[3], 0, "Surround must be transparent")
        XCTAssertEqual(live[(68 * 380 + 190) * 4 + 3], 255)
        // The F is to the left of the first bar. Test the glyph itself
        // rather than counting a change in the background colour.
        let stride = 1700
        var atlas = [UInt8](repeating: 0, count: stride * 480)
        gpu.letters.getBytes(&atlas, bytesPerRow: stride,
                             from: MTLRegionMake2D(0, 0, stride, 480), mipmapLevel: 0)
        XCTAssertLessThan(atlas[213 * stride + 310], 128)
        XCTAssertGreaterThan(atlas[240 * stride + 525], 128, "Split in the sun")
        XCTAssertLessThan(atlas[190 * stride + 525], 128)
        XCTAssertTrue((180..<280).contains { y in
            atlas[(y * stride + 765)..<(y * stride + 880)].contains { $0 < 128 }
        })
        XCTAssertNotEqual(live, done)
    }
}
