import Foundation

/// The only audio-derived input is the smoothed meter level. Never pass PCM
/// samples, partials or the actual transcript to the renderer.
struct VelvetFrame {
    var seed: SIMD4<Float>
    var shape: SIMD4<Float>
    var clock: SIMD4<Float>
    var state: SIMD4<Float>
    var low: SIMD4<Float>
    var high: SIMD4<Float>

    static let passDuration = 4.2
    static let count = 24
    static let period = passDuration * Double(count)

    // Match the unsigned 32-bit arithmetic of the approved 24-wave study.
    // These are visual parameters only, with one stable seed per pass.
    private struct Wave {
        var bits: UInt32

        mutating func next() -> Float {
            bits &+= 0x6d2b79f5
            var a = (bits ^ (bits >> 15)) &* (bits | 1)
            a ^= a &+ ((a ^ (a >> 7)) &* (a | 61))
            return Float(a ^ (a >> 14)) / 4_294_967_296
        }

        mutating func vector() -> SIMD4<Float> { SIMD4(next(), next(), next(), next()) }
    }

    init(elapsed: Double, firstWave: Int, level: Double, finish: Double,
         pulse: Double, reduced: Bool, reveal: Double = 1) {
        let age = elapsed.isFinite ? max(0, elapsed) : 0
        let cycle = reduced ? 1.86 : age.truncatingRemainder(dividingBy: Self.period)
        let pass = Int(cycle / Self.passDuration + 1e-10)
        let index = reduced ? 0 : (firstWave + pass) % Self.count
        var wave = Wave(bits: (UInt32(index + 1) &* 0x9e3779b1) ^ 183_527)
        seed = wave.vector()
        shape = wave.vector()
        let t = max(0, cycle / Self.passDuration - Double(pass))
        let path = t + (0.020 * (Double(shape.w) - 0.5) - 0.014) * sin(2 * .pi * t)
        let orbit = cycle * 23 * 4.4 / Self.period + 0.14
        let energy = min(1, max(0, level)) * (1 - finish)
        clock = SIMD4(Float(t), Float(-0.802 + 2.604 * path), Float(orbit), Float(energy))
        state = SIMD4(Float(finish), Float(reduced ? 0 : pulse), 0, 0)
        func bar(_ i: Int) -> Float {
            let value = PillMotion.height(i, level: level, time: age, reduceMotion: reduced)
            return Float((3 + (value - 3) * reveal) * (1 - 0.68 * finish))
        }
        low = SIMD4(bar(0), bar(1), bar(2), bar(3))
        high = SIMD4(bar(4), bar(5), bar(6), 0)
    }
}
