import SwiftUI

/// Retarget from the current displayed value, even between microphone buffers.
/// Time constants are independent of input buffer size and display refresh rate.
struct SpeechEnvelope {
    private var start = 0.0
    private var target = 0.0
    private var changedAt = 0.0

    mutating func receive(_ sample: Float, at time: TimeInterval) {
        let next = sample.isFinite ? min(1, max(0, (Double(sample) - 0.08) / 0.92)) : 0
        guard next != target else { return }
        start = value(at: time)
        changedAt = time
        target = next
    }

    func value(at time: TimeInterval) -> Double {
        let tau = target > start ? 0.045 : 0.155
        return target + (start - target) * exp(-max(0, time - changedAt) / tau)
    }
}

enum PillMotion {
    static let resting: [Double] = [7, 12, 15, 24, 15, 12, 7]

    static func reveal(after elapsed: Double) -> Double {
        let t = min(1, max(0, elapsed / 0.26))
        return 1 - pow(1 - t, 3)
    }

    /// One quick acknowledgement, followed by a softer heartbeat. Both
    /// curves start and end at rest. The clock starts on microphone stop.
    struct Finishing {
        let progress: Double
        let pulse: Double

        init(elapsed: Double, reduceMotion: Bool) {
            guard !reduceMotion else {
                progress = 1
                pulse = 0
                return
            }
            let t = max(0, elapsed)
            progress = 1 - pow(1 - min(1, t / 0.16), 3)
            let first = t < 0.44
            let phase = first ? t / 0.44 : (t - 0.44).truncatingRemainder(dividingBy: 0.92) / 0.92
            pulse = (first ? 1 : 0.56) * pow(sin(.pi * phase), 2)
        }
    }

    static func height(_ index: Int, level: Double, time: Double,
                       reduceMotion: Bool) -> CGFloat {
        let i = Double(index)
        let rest = resting[index]
        let breath = reduceMotion ? 0 : 0.035 * sin(time * 2.45 + i * 0.28)
        let quiet = rest * (1 + breath)
        let variation = reduceMotion ? 1 : 0.86 + 0.09 * sin(time * 10 + i * 1.15)
            + 0.05 * sin(time * 16 - i * 0.88)
        let peak = 38 - abs(i - 3) * 4.5
        return quiet + (peak - quiet) * level * variation
    }
}

struct WaveformView: View {
    let level: Double
    let time: Double
    let reveal: Double
    let reduceMotion: Bool

    private static let barWidth: CGFloat = 3
    private static let spacing: CGFloat = 4

    var body: some View {
        HStack(alignment: .center, spacing: Self.spacing) {
            ForEach(PillMotion.resting.indices, id: \.self) { i in
                let h = PillMotion.height(i, level: level, time: time,
                                          reduceMotion: reduceMotion)
                Capsule(style: .continuous)
                    .fill(barGradient)
                    .frame(width: Self.barWidth, height: 3 + (h - 3) * reveal)
            }
        }
    }

    /// White-to-silver vertical gradient (spec: top #FFF, mid #DADAE2, bot #898A94).
    private var barGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .white,                                              location: 0.0),
                .init(color: Color(red: 0.855, green: 0.855, blue: 0.886),        location: 0.5),
                .init(color: Color(red: 0.537, green: 0.541, blue: 0.580),        location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}
