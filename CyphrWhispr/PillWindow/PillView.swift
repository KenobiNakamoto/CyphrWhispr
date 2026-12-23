import SwiftUI
import QuartzCore

/// High-level animation phase the pill is in. Maps loosely from `AppState` —
/// the coordinator pushes state changes into PillViewModel.
enum PillPhase: Equatable, Hashable, Sendable {
    case idle
    /// First-of-session (or post-model-switch) cinematic appearance.
    /// `progress` is the normalised 0…1 timeline driven by `PillViewModel.playSpawn(duration:)`.
    /// `PillView.body` reads `SpawnTimeline.state(at: progress)` to render the staged motion.
    case spawning(progress: Double)
    /// Install intro animation (figure spawn + push + label-in). Driven by
    /// `PillViewModel.playInstallSpawn(duration:)`. Progress is 0…1.
    case installSpawning(progress: Double)
    /// Compile-progress display. The pill is static; only the rim sweeps.
    /// `progress` is the rim's leading-edge fraction 0…1, driven by
    /// `PillViewModel.setInstallProgress(_:)`.
    case installCompiling(progress: Double)
    /// Install outro animation (rim fade + label fade + circle traverse +
    /// bar cascade + comet ignite). Driven by `PillViewModel.playInstallOutro(duration:)`.
    case installOutro(progress: Double)
    case armed
    case listening
    case processing
}

@MainActor
final class PillViewModel: ObservableObject {
    @Published var phase: PillPhase = .idle {
        didSet {
            if phase == .processing && oldValue != .processing {
                processingStart = CACurrentMediaTime()
            }
        }
    }
    private(set) var processingStart = 0.0
    private(set) var openingStart = -Double.infinity
    private(set) var envelope = SpeechEnvelope()
    @Published var level: Float = 0 {
        didSet { envelope.receive(level, at: CACurrentMediaTime()) }
    }

    private(set) var firstWave = 0

    func beginRecording(firstWave: Int = Int.random(in: 0..<VelvetFrame.count)) {
        self.firstWave = firstWave

        envelope = SpeechEnvelope()
        level = 0
        openingStart = CACurrentMediaTime()
        phase = .armed
    }

    var isRecording: Bool { phase == .armed || phase == .listening }

    /// Drives the spawn animation from `progress = 0` to `progress = 1` over
    /// `duration` seconds, then sets `phase = .armed`. Polls at ~60Hz, which
    /// is plenty for SwiftUI's diff-based body re-evaluation.
    ///
    /// Calling this while another spawn is in flight cancels the previous
    /// one (last-write-wins). Returns `true` if the animation ran to
    /// completion, `false` if it was cancelled. The boolean lets the
    /// caller distinguish "phase == .armed because spawn finished" from
    /// "phase happened to be .armed because something else moved it" — the
    /// race exists because audio-level updates can promote `.armed` to
    /// `.listening` the instant the spawn ends.
    @discardableResult
    func playSpawn(duration: TimeInterval = 3.6) async -> Bool {
        spawnTask?.cancel()
        let task = Task<Bool, Never> { @MainActor in
            let start = CACurrentMediaTime()
            phase = .spawning(progress: 0)
            while !Task.isCancelled {
                let elapsed = CACurrentMediaTime() - start
                let t = min(1.0, elapsed / duration)
                phase = .spawning(progress: t)
                if t >= 1.0 { break }
                try? await Task.sleep(nanoseconds: 16_000_000)  // ~60fps
            }
            if Task.isCancelled { return false }
            phase = .armed
            return true
        }
        spawnTask = task
        return await task.value
    }

    /// Aborts an in-flight spawn animation. Phase stays at whatever
    /// `.spawning(progress:)` value the timeline last published — the
    /// caller is responsible for the next phase transition (typically
    /// `.idle` via `PillWindowController.hide()`).
    func cancelSpawn() {
        spawnTask?.cancel()
        spawnTask = nil
    }

    private var spawnTask: Task<Bool, Never>?
    private var installSpawnTask: Task<Bool, Never>?
    private var installOutroTask: Task<Bool, Never>?

    /// Drives the install intro from `progress = 0` to `progress = 1` over
    /// `duration` seconds, then sets `phase = .installCompiling(progress: 0)`.
    /// Polls at ~60Hz. Returns `true` if it ran to completion, `false` if cancelled.
    @discardableResult
    func playInstallSpawn(duration: TimeInterval = 2.0) async -> Bool {
        installSpawnTask?.cancel()
        let task = Task<Bool, Never> { @MainActor in
            let start = CACurrentMediaTime()
            phase = .installSpawning(progress: 0)
            while !Task.isCancelled {
                let elapsed = CACurrentMediaTime() - start
                let t = min(1.0, elapsed / duration)
                phase = .installSpawning(progress: t)
                if t >= 1.0 { break }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            if Task.isCancelled { return false }
            phase = .installCompiling(progress: 0)
            return true
        }
        installSpawnTask = task
        return await task.value
    }

    /// Updates the rim sweep progress while in `.installCompiling`. Clamps to [0, 1].
    /// Caller must already be in the `.installCompiling` phase; calling this from
    /// any other phase is a no-op (defensive — avoids accidentally yanking the
    /// pill out of an idle/spawning state).
    func setInstallProgress(_ p: Double) {
        let clamped = min(max(p, 0), 1)
        if case .installCompiling = phase {
            phase = .installCompiling(progress: clamped)
        }
    }

    /// Drives the install outro from `progress = 0` to `progress = 1` over
    /// `duration` seconds, then sets `phase = .armed`. Returns `true` on
    /// completion, `false` if cancelled.
    @discardableResult
    func playInstallOutro(duration: TimeInterval = 1.3) async -> Bool {
        installOutroTask?.cancel()
        let task = Task<Bool, Never> { @MainActor in
            let start = CACurrentMediaTime()
            phase = .installOutro(progress: 0)
            while !Task.isCancelled {
                let elapsed = CACurrentMediaTime() - start
                let t = min(1.0, elapsed / duration)
                phase = .installOutro(progress: t)
                if t >= 1.0 { break }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            if Task.isCancelled { return false }
            phase = .armed
            return true
        }
        installOutroTask = task
        return await task.value
    }

    /// Cancels both install intro and outro in-flight tasks. Phase is left at
    /// whatever value the latest tick published; caller decides next phase.
    func cancelInstall() {
        installSpawnTask?.cancel(); installSpawnTask = nil
        installOutroTask?.cancel(); installOutroTask = nil
    }
}

/// The interactive preview and floating panel share the same rendering path.
struct PillView: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || prefs.reducePillMotion }
    @ObservedObject var viewModel: PillViewModel
    @ObservedObject private var velvet = VelvetStore.shared
    @ObservedObject var prefs: PreferencesStore = .shared

    // Visible pill geometry — half of the previous spec size.
    private static let pillWidth: CGFloat = 170
    private static let pillHeight: CGFloat = 48

    // Idle-pill bar group geometry (from the high-fidelity mockup).
    // First bar's left edge sits at x=90; 7 bars × 3pt + 6 gaps × 4pt = 45pt total.
    private static let waveformX: CGFloat = 90
    private static let waveformWidth: CGFloat = 45  // 7×3 + 6×4

    var body: some View {
        Group {
            switch viewModel.phase {
            case .spawning(let progress):
                spawnBody(progress: progress)
            case .installSpawning(let progress):
                installSpawnBody(progress: progress)
            case .installCompiling(let fraction):
                installCompileBody(rimFraction: fraction)
            case .installOutro(let progress):
                installOutroBody(progress: progress)
            case .idle, .armed, .listening, .processing:
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: viewModel.phase == .idle || reduceMotion)) { _ in
                    let now = CACurrentMediaTime()
                    if prefs.pillStyle == .velvetFold, let gpu = velvet.pipelines {
                        velvetBody(at: now, pipelines: gpu)
                    } else {
                        normalBody(at: now)
                    }
                }
            }
        }
        .frame(width: Self.pillWidth, height: Self.pillHeight)
        .padding(EdgeInsets(top: 36, leading: 36, bottom: 48, trailing: 36))
        .scaleEffect(prefs.pillSize.scale)
        .frame(width: prefs.pillSize.panelSize.width, height: prefs.pillSize.panelSize.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Dictation")
        .accessibilityValue(viewModel.phase == .processing ? "Recording stopped. Finishing transcription" :
                            viewModel.isRecording ? "Listening" : "Preparing")
    }

    private func velvetBody(at time: Double, pipelines: VelvetPipelines) -> some View {
        let start = viewModel.openingStart
        let idle = viewModel.phase == .idle
        let age = idle ? 1.86 : (start.isFinite ? time - start : time)
        let opening = reduceMotion || idle ? 1 : PillMotion.reveal(after: age)
        let stopped = viewModel.phase == .processing
        let finishing = stopped ? PillMotion.Finishing(elapsed: time - viewModel.processingStart,
                                                       reduceMotion: reduceMotion) : nil
        let level = idle ? 0 : viewModel.envelope.value(at: stopped ? viewModel.processingStart : time)
        let input = VelvetFrame(elapsed: age, firstWave: viewModel.firstWave, level: level,
                                finish: finishing?.progress ?? 0, pulse: finishing?.pulse ?? 0,
                                reduced: reduceMotion, reveal: opening)
        return ZStack {
            Capsule(style: .continuous)
                .fill(Color.black)
                .frame(width: 169, height: 47)
                .shadow(color: .black.opacity(0.5), radius: 13, y: 8)
            VelvetView(pipelines: pipelines, frame: input)
                .frame(width: 190, height: 68)
                .allowsHitTesting(false)
        }
        .frame(width: Self.pillWidth, height: Self.pillHeight)
        .scaleEffect(x: 0.78 + 0.22 * opening, y: 0.88 + 0.12 * opening)
        .offset(y: 5 * (1 - opening))
        .opacity(min(1, opening * 1.8))
    }

    private func normalBody(at time: Double) -> some View {
        let elapsed = time - viewModel.openingStart
        let opening = reduceMotion ? 1 : PillMotion.reveal(after: elapsed)
        let bars = reduceMotion ? 1 : PillMotion.reveal(after: elapsed - 0.035)
        let stopped = viewModel.phase == .processing
        let stop = stopped ? PillMotion.Finishing(elapsed: time - viewModel.processingStart,
                                                   reduceMotion: reduceMotion) : nil
        let mix = stop?.progress ?? 0
        let pulse = stop?.pulse ?? 0
        // Freeze the last captured frame while it dissolves. No microphone
        // movement or orbit should imply ongoing capture during finalization.
        let sampleTime = stopped ? viewModel.processingStart : time
        let level = viewModel.envelope.value(at: sampleTime)
        let liveLevel = level * (1 - mix)
        let shape = Capsule(style: .continuous)
        return ZStack(alignment: .leading) {
            // A soft flash across the entire capsule marks the end of capture.
            shape
                .fill(Color.black)
                .overlay(shape.fill(prefs.accent.opacity(0.10 * mix + 0.14 * pulse)))
                .overlay(shape.fill(.white.opacity(0.045 * mix + 0.085 * pulse)))
                .frame(width: Self.pillWidth, height: Self.pillHeight)
                .shadow(color: .black.opacity(0.50), radius: 16, x: 0, y: 8)
                .shadow(color: .black.opacity(0.20), radius: 3, x: 0, y: 1)

            // Triangle — left edge at x=22. ZStack(alignment: .leading) already
            // centers children vertically (alignment is leading-horizontal +
            // center-vertical), so we only specify x.
            DownTriangle()
                .fill(Color.cwFg1)
                .overlay(
                    DownTriangle()
                        .stroke(Color.cwFg1, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                )
                .frame(width: 18, height: 16)
                .offset(x: 22)

            // Circle — left edge at x=47, vertical centring inherited from
            // ZStack alignment. Preserves the .listening level-bump scale.
            SolarSun()
                .fill(Color.cwFg1)
                .frame(width: 17, height: 17)
                .scaleEffect(reduceMotion ? 1 : 1 + liveLevel * 0.09)
                .offset(x: 47)

            // Waveform — first bar's left edge at x=90, group is exactly 45pt
            // wide (7 bars × 3pt + 6 gaps × 4pt). Pinning the frame to that
            // width makes the bar X positions pixel-deterministic instead of
            // depending on HStack flow.
            if mix < 1 {
                WaveformView(level: level, time: sampleTime, reveal: bars, reduceMotion: reduceMotion)
                    .frame(width: Self.waveformWidth, height: Self.pillHeight)
                    .scaleEffect(y: 1 - mix * 0.7)
                    .opacity(max(0, 1 - 1.6 * mix))
                    .offset(x: Self.waveformX)
            }
            if stopped {
                Text("Finishing")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 80)
                    .offset(x: 73)
                    .opacity(max(0, 1.4 * mix - 0.4))
            }
        }
        .frame(width: Self.pillWidth, height: Self.pillHeight, alignment: .leading)
        .overlay(RimHighlights(visible: viewModel.phase != .idle,
                               animating: false,
                               intensity: 0.65 + 0.3 * liveLevel,
                               level: Float(liveLevel),
                               accent: prefs.accent,
                               accentSecondary: prefs.accentSecondary,
                               sampleTime: reduceMotion ? 0 : sampleTime))
        .overlay(shape.strokeBorder(.white.opacity(0.22 * mix + 0.45 * pulse), lineWidth: 1.2))
        .shadow(color: prefs.accent.opacity(0.12 * mix + 0.45 * pulse), radius: 11)
        .scaleEffect(1 + 0.018 * pulse)
        .scaleEffect(x: 0.78 + 0.22 * opening, y: 0.88 + 0.12 * opening)
        .offset(y: 5 * (1 - opening))
        .opacity(min(1, opening * 1.8))
    }

    /// Renders the pill mid-spawn: figures positioned by absolute offsets
    /// inside a width-animated capsule, bars individually positioned (so
    /// their reveal cascade is independent of the HStack flow), and the
    /// comet rim faded in via the rimOpacity multiplier.
    @ViewBuilder
    private func spawnBody(progress: Double) -> some View {
        let s = SpawnTimeline.state(at: progress)
        let shape = Capsule(style: .continuous)

        ZStack(alignment: .leading) {
            // Capsule body — pure black, animated width. Shadows attached HERE
            // (not on the outer ZStack frame) so they track the visible capsule
            // size during seed/anticipation phases instead of leaking ahead at
            // the full 170pt outer frame.
            shape
                .fill(Color.black)
                .frame(width: s.pillWidth, height: Self.pillHeight)
                .shadow(color: .black.opacity(0.50 * s.figureOpacity), radius: 16, x: 0, y: 8)
                .shadow(color: .black.opacity(0.20 * s.figureOpacity), radius: 3, x: 0, y: 1)

            // Triangle — absolute X by SpawnTimeline.triangleX. Vertical
            // centring inherited from ZStack(alignment: .leading).
            DownTriangle()
                .fill(Color.cwFg1)
                .frame(width: 18, height: 16)
                .opacity(s.figureOpacity)
                .scaleEffect(s.figureScale)
                .offset(x: s.triangleX)

            // Circle — absolute X by SpawnTimeline.dotX.
            SolarSun()
                .fill(Color.cwFg1)
                .frame(width: 17, height: 17)
                .opacity(s.figureOpacity)
                .scaleEffect(s.figureScale)
                .offset(x: s.dotX)

            // Bars — seven individual capsules at the pixel-exact columns
            // used by the idle waveform. Matching the idle geometry here
            // means the spawn end-frame is pixel-identical to the idle
            // frame, so there is no reflow when the view flips to
            // `normalBody`. Plain white during reveal — the silver gradient
            // takes over once the pill transitions to `.armed`. Vertical
            // centring inherited from ZStack alignment.
            ForEach(0..<7, id: \.self) { i in
                let barHeight = SpawnTimeline.barHeights[i]
                Capsule()
                    .fill(Color.cwFg1)
                    .frame(width: SpawnTimeline.barWidth, height: barHeight)
                    .opacity(s.barOpacities[i])
                    .offset(x: SpawnTimeline.barColumns[i])
            }
        }
        .frame(width: Self.pillWidth, height: Self.pillHeight, alignment: .leading)
        // Rim halo only after ignite — opacity ramps 0 → 1 in the ignite phase
        .overlay(
            RimHighlights(visible: true,
                          animating: true,
                          intensity: 0.85,
                          level: 0.0,
                          accent: Color.cwAccent,
                          accentSecondary: Color.cwAccentSecondary)
                .opacity(s.rimOpacity)
        )
    }
}

// MARK: - Install animation bodies

extension PillView {
    /// First-install intro: figures spawn at the seed-pill geometry (63 × 48),
    /// pill compresses to 60 during anticipation, then symmetrically expands to
    /// the full 170 with figures pinned to walls. Label fades in during the
    /// final hold phase. Pure render — all motion math comes from
    /// `InstallTimeline.introState(at:)`.
    @ViewBuilder
    fileprivate func installSpawnBody(progress: Double) -> some View {
        let s = InstallTimeline.introState(at: progress)
        let shape = Capsule(style: .continuous)

        ZStack(alignment: .leading) {
            shape
                .fill(Color.black)
                .frame(width: s.pillWidth, height: Self.pillHeight)
                .shadow(color: .black.opacity(0.50 * s.figureOpacity), radius: 16, x: 0, y: 8)
                .shadow(color: .black.opacity(0.20 * s.figureOpacity), radius: 3, x: 0, y: 1)

            // Vertical centring inherited from ZStack(alignment: .leading).
            DownTriangle()
                .fill(Color.cwFg1)
                .frame(width: 18, height: 16)
                .opacity(s.figureOpacity)
                .scaleEffect(s.figureScale)
                .offset(x: s.triangleX)

            SolarSun()
                .fill(Color.cwFg1)
                .frame(width: 17, height: 17)
                .opacity(s.figureOpacity)
                .scaleEffect(s.figureScale)
                .offset(x: s.dotX)

            // Compiling label — fades in only during the post-push hold phase.
            // Frame matches the FULL pill width so the text remains centred
            // even though the capsule itself is animating its width earlier
            // in the timeline. Rendered behind a guard so the label doesn't
            // briefly pop in for one frame at the boundary between push and
            // hold (labelOpacity == 0 there) — wasted work AND a flicker.
            if s.labelOpacity > 0 {
                Text("compiling")
                    .font(.system(size: 12, weight: .regular))
                    .tracking(0.5)
                    .foregroundColor(Color.cwFg1.opacity(0.85 * s.labelOpacity))
                    .frame(width: Self.pillWidth, height: Self.pillHeight)
                    .offset(y: s.labelOffsetY)
            }
        }
        .frame(width: Self.pillWidth, height: Self.pillHeight, alignment: .leading)
    }

    /// Compile-progress display. Pill is static at full width; figures sit at
    /// the install-hold positions (triangle at 12, circle at 141); the
    /// determinate rim sweep is the only animated element. The "compiling"
    /// label breathes between 85 % and 100 % opacity on a 3 s sine cycle so
    /// the user can tell at a glance the app hasn't frozen.
    @ViewBuilder
    fileprivate func installCompileBody(rimFraction: Double) -> some View {
        let shape = Capsule(style: .continuous)

        ZStack(alignment: .leading) {
            shape
                .fill(Color.black)
                .frame(width: Self.pillWidth, height: Self.pillHeight)
                .shadow(color: .black.opacity(0.50), radius: 16, x: 0, y: 8)
                .shadow(color: .black.opacity(0.20), radius: 3, x: 0, y: 1)

            // Vertical centring inherited from ZStack(alignment: .leading).
            DownTriangle()
                .fill(Color.cwFg1)
                .frame(width: 18, height: 16)
                .offset(x: InstallTimeline.triPinnedX)

            SolarSun()
                .fill(Color.cwFg1)
                .frame(width: 17, height: 17)
                .offset(x: InstallTimeline.dotPushEndX)

            // Breathing "compiling" label, centred within the pill bounds.
            // TimelineView gives us a 60 Hz redraw clock; the sine drives the
            // opacity oscillation. `paused: false` is fine here — the entire
            // view is conditionally rendered by PillView.body, so this clock
            // dies the moment the phase leaves `.installCompiling`.
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: false)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 3.0) / 3.0
                let breath = 0.85 + 0.15 * (sin(phase * 2 * .pi) * 0.5 + 0.5)
                Text("compiling")
                    .font(.system(size: 12, weight: .regular))
                    .tracking(0.5)
                    .foregroundColor(Color.cwFg1.opacity(breath))
                    .frame(width: Self.pillWidth, height: Self.pillHeight)
            }
        }
        .frame(width: Self.pillWidth, height: Self.pillHeight, alignment: .leading)
        .overlay(
            ProgressRim(fraction: rimFraction,
                        accent: Color.cwAccent,
                        accentSecondary: Color.cwAccentSecondary)
        )
    }

    /// Outro: rim fades out, label fades down + drops 4 pt, circle slides
    /// 141 → 47 with the triangle following 12 → 22, bars cascade in
    /// right-to-left, then the steady-state comet rim ignites. End-frame is
    /// pixel-identical to the canonical idle pill (verified by the same
    /// `barIdleColumns` / `barIdleHeights` constants the idle layout uses).
    @ViewBuilder
    fileprivate func installOutroBody(progress: Double) -> some View {
        let s = InstallTimeline.outroState(at: progress)
        let shape = Capsule(style: .continuous)

        ZStack(alignment: .leading) {
            shape
                .fill(Color.black)
                .frame(width: Self.pillWidth, height: Self.pillHeight)
                .shadow(color: .black.opacity(0.50), radius: 16, x: 0, y: 8)
                .shadow(color: .black.opacity(0.20), radius: 3, x: 0, y: 1)

            // Triangle slides 12 → 22 over the circle-traverse window, in
            // sync with the circle. Read the value from the timeline rather
            // than hardcoding 22 so the slide reads as smooth. Vertical
            // centring inherited from ZStack(alignment: .leading).
            DownTriangle()
                .fill(Color.cwFg1)
                .frame(width: 18, height: 16)
                .offset(x: s.triangleX)

            SolarSun()
                .fill(Color.cwFg1)
                .frame(width: 17, height: 17)
                .offset(x: s.dotX)

            // Bars cascade in right-to-left, with a small upward fade-in
            // translate (3 → 0 via barOffsetsY). Heights and X-columns are
            // the same idle constants used by the resting waveform —
            // guarantees the outro end-frame matches the idle frame
            // exactly. Vertical centring inherited from ZStack alignment;
            // we only apply the per-bar y-translate from the timeline.
            ForEach(0..<7, id: \.self) { i in
                let h = InstallTimeline.barIdleHeights[i]
                Capsule()
                    .fill(Self.barGradient)
                    .frame(width: InstallTimeline.barWidth, height: h)
                    .opacity(s.barOpacities[i])
                    .offset(x: InstallTimeline.barIdleColumns[i],
                            y: s.barOffsetsY[i])
            }

            // Label fading out + drifting downward. Same guard as the intro:
            // skip the Text entirely once labelOpacity hits 0 to avoid a
            // wasted view in the cascade phase.
            if s.labelOpacity > 0 {
                Text("compiling")
                    .font(.system(size: 12, weight: .regular))
                    .tracking(0.5)
                    .foregroundColor(Color.cwFg1.opacity(0.85 * s.labelOpacity))
                    .frame(width: Self.pillWidth, height: Self.pillHeight)
                    .offset(y: s.labelOffsetY)
            }
        }
        .frame(width: Self.pillWidth, height: Self.pillHeight, alignment: .leading)
        // Determinate progress rim, fading out as the outro begins. We render
        // it at fraction = 1.0 (full sweep) and just modulate opacity — the
        // user already saw it complete its sweep at the end of the compile
        // phase, so the outro simply dissolves it.
        .overlay(
            ProgressRim(fraction: 1.0,
                        accent: Color.cwAccent,
                        accentSecondary: Color.cwAccentSecondary)
                .opacity(s.rimOpacity)
        )
        // Steady-state comet rim, igniting AFTER the progress rim has
        // fully faded. Brightness flash is a gaussian peak at p ≈ 0.4.
        .overlay(
            RimHighlights(visible: s.cometOpacity > 0,
                          animating: true,
                          intensity: 0.85 * s.cometBrightness,
                          level: 0,
                          accent: Color.cwAccent,
                          accentSecondary: Color.cwAccentSecondary)
                .opacity(s.cometOpacity)
        )
    }

    /// Vertical white → silver → graphite gradient used by both the cascading
    /// outro bars and the idle waveform. Defined once as a static so the two
    /// render paths stay visually identical pixel-for-pixel.
    fileprivate static let barGradient = LinearGradient(
        stops: [
            .init(color: .white,                                              location: 0.0),
            .init(color: Color(red: 0.855, green: 0.855, blue: 0.886),        location: 0.5),
            .init(color: Color(red: 0.537, green: 0.541, blue: 0.580),        location: 1.0)
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

// MARK: - Progress rim (determinate sweep)

/// Capsule outline drawn starting at top-centre and going clockwise, trimmed
/// to `fraction` of the perimeter. Two stacked strokes: a 5 pt blurred halo
/// + a 2.5 pt crisp core with a leading-edge gradient. Implemented in a
/// `Canvas` so we control the exact path geometry (SwiftUI's `Capsule().trim`
/// doesn't guarantee where the trim starts).
///
/// `fraction == 1.0` draws the full perimeter — the outro relies on this
/// when it fades a completed rim out.
private struct ProgressRim: View {
    let fraction: Double
    let accent: Color
    let accentSecondary: Color

    var body: some View {
        Canvas { ctx, size in
            // Build the path fresh every frame — the `Path` is cheap, and
            // building inside the Canvas closure means it's always sized to
            // the current bounds (no stale geometry on resize / preview swap).
            let path = Self.capsulePath(in: CGRect(origin: .zero, size: size))
            let safeFraction = max(0.0001, min(1.0, fraction))
            let trimmed = path.trimmedPath(from: 0, to: safeFraction)

            // 1. Blurred halo — bleeds outside the capsule edge for the soft
            //    accent-coloured glow.
            ctx.opacity = 0.55
            ctx.addFilter(.blur(radius: 3))
            ctx.stroke(trimmed,
                       with: .color(accent.opacity(0.35)),
                       lineWidth: 5)

            // 2. Crisp core — leading edge bright (white-tipped), trailing
            //    end fades into the cooler accent-secondary so the sweep
            //    reads as a comet-of-light rather than a hard moving stripe.
            ctx.opacity = 1
            ctx.addFilter(.blur(radius: 0))
            ctx.stroke(trimmed,
                       with: .linearGradient(
                           Gradient(stops: [
                               .init(color: accentSecondary.opacity(0.6), location: 0.0),
                               .init(color: accent,                       location: 0.5),
                               .init(color: .white.opacity(0.85),         location: 1.0),
                           ]),
                           startPoint: .zero,
                           endPoint: CGPoint(x: size.width, y: size.height)
                       ),
                       lineWidth: 2.5)
        }
    }

    /// Capsule outline, *starting at top-centre and going clockwise*. Five
    /// segments: top-half line → right semicircle → bottom-edge line → left
    /// semicircle → final line back to top centre. The explicit move + line
    /// to top-centre is what guarantees `trimmedPath(from: 0, ...)` begins at
    /// 12 o'clock instead of wherever SwiftUI's default capsule trim starts.
    private static func capsulePath(in rect: CGRect) -> Path {
        let r = rect.height / 2
        let mid = rect.width / 2

        var p = Path()
        p.move(to: CGPoint(x: mid, y: 0))
        // Top-right edge segment.
        p.addLine(to: CGPoint(x: rect.maxX - r, y: 0))
        // Right rounded end (down through 3 o'clock to 6 o'clock).
        p.addArc(center: CGPoint(x: rect.maxX - r, y: r),
                 radius: r,
                 startAngle: .degrees(-90),
                 endAngle: .degrees(90),
                 clockwise: false)
        // Bottom edge.
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        // Left rounded end (up through 9 o'clock to 12 o'clock).
        p.addArc(center: CGPoint(x: rect.minX + r, y: r),
                 radius: r,
                 startAngle: .degrees(90),
                 endAngle: .degrees(270),
                 clockwise: false)
        // Final line back to top-centre, closing the loop.
        p.addLine(to: CGPoint(x: mid, y: 0))
        return p
    }
}

// MARK: - Rim highlights

/// All the rim treatment in one view, layered back-to-front:
///   1. **Outer halo**: a blurred stroke of the moving conic gradient. Sits
///      outside the capsule edge thanks to the blur — this is the "high-quality
///      glow" without colouring the body.
///   2. **Static rim**: subtle 1pt white border so the pill always has a
///      defined edge, even between comet sweeps.
///   3. **Comet highlight**: the bright conic-gradient sliver that orbits.
private struct RimHighlights: View {
    /// Whether the rim is visible at all. When false, the whole component
    /// renders nothing — used for the `.idle` state and during the early
    /// (pre-ignite) phases of the spawn animation. Visibility transitions
    /// fade gently via the .opacity animation.
    let visible: Bool
    /// Whether the comet animation should keep ticking. Pause it during
    /// `.idle` to save CPU; keep it running during all active phases AND
    /// during the spawn animation (the comet should already be orbiting
    /// when the rim fades in at ignite).
    let animating: Bool
    /// Brightness multiplier for the halo glow. ~0.65 for armed/processing,
    /// 0.95 for listening, 0.85 for the spawn ignite to feel "alive."
    let intensity: Double
    /// Audio level — adds a subtle bump to the halo when speaking.
    let level: Float
    /// User-chosen accent — drives the bright core of the comet sweep.
    let accent: Color
    /// Cooler counterpart (hue-shifted accent) — drives the trailing fade.
    let accentSecondary: Color

    /// One fixed loop duration regardless of phase. The earlier per-phase
    /// speed change caused the comet's angle to JUMP at the moment phase
    /// changed because the angle is `t / loopDuration` and we suddenly
    /// divided by a different number. Single constant keeps the orbit
    /// continuous; we react to phase via `intensity` and `visible` instead.
    private static let loopDuration: Double = 4.4
    var sampleTime: Double? = nil

    var body: some View {
        if let sampleTime {
            rim(at: sampleTime)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !animating)) { _ in
                rim(at: CACurrentMediaTime())
            }
        }
    }

    @ViewBuilder private func rim(at t: Double) -> some View {
        let angle = (t / Self.loopDuration * 360).truncatingRemainder(dividingBy: 360)
        let levelBump = 0.30 * Double(min(max(level, 0), 1))

        ZStack {
            // 1. Outer halo (blurred stroke of the comet — bleeds beyond the rim)
            Capsule(style: .continuous)
                .stroke(cometGradient(angle: angle), lineWidth: 4)
                .blur(radius: 5)
                .opacity(0.55 * (intensity + levelBump))

            // 2. Static rim — 1pt subtle white edge always present while active
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)

            // 3. Comet highlight — crisp neon sliver that orbits the rim
            Capsule(style: .continuous)
                .strokeBorder(cometGradient(angle: angle), lineWidth: 1.4)
        }
        .opacity(visible ? 1 : 0)
        .animation(.easeInOut(duration: 0.22), value: visible)
    }

    /// The conic gradient: a band of icy white + the user's accent + the
    /// hue-shifted secondary, with very gentle alpha falloff on both ends so
    /// the leading and trailing edges feather into transparency instead of
    /// cutting off. Result: a soft "comet of light" rather than a hard moving
    /// stripe — and one that retints whenever the user picks a new accent.
    private func cometGradient(angle: Double) -> AngularGradient {
        AngularGradient(
            gradient: Gradient(stops: [
                .init(color: .clear,                          location: 0.00),
                .init(color: .clear,                          location: 0.30),
                // Long, soft leading edge: clear → white over ~25% of perimeter
                .init(color: .white.opacity(0.05),            location: 0.36),
                .init(color: .white.opacity(0.18),            location: 0.44),
                .init(color: .white.opacity(0.45),            location: 0.52),
                .init(color: .white.opacity(0.78),            location: 0.58),
                // Core of the comet: white → accent → secondary
                .init(color: accent.opacity(0.85),            location: 0.66),
                .init(color: accentSecondary.opacity(0.65),   location: 0.72),
                // Long, soft trailing edge: secondary → clear over ~22%
                .init(color: accentSecondary.opacity(0.30),   location: 0.78),
                .init(color: accentSecondary.opacity(0.12),   location: 0.85),
                .init(color: .clear,                          location: 0.92),
                .init(color: .clear,                          location: 1.00),
            ]),
            center: .center,
            angle: .degrees(angle)
        )
    }
}

// MARK: - Down triangle shape

private struct DownTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

#Preview {
    let vm = PillViewModel()
    vm.phase = .listening
    vm.level = 0.55
    return PillView(viewModel: vm)
        .frame(width: 260, height: 120)
        .background(Color(red: 0.05, green: 0.05, blue: 0.07))
}

#Preview("Spawning - mid push") {
    let vm = PillViewModel()
    vm.phase = .spawning(progress: 0.40)
    return PillView(viewModel: vm)
        .frame(width: 260, height: 120)
        .background(Color(red: 0.05, green: 0.05, blue: 0.07))
}

#Preview("Spawning - traverse") {
    let vm = PillViewModel()
    vm.phase = .spawning(progress: 0.70)
    return PillView(viewModel: vm)
        .frame(width: 260, height: 120)
        .background(Color(red: 0.05, green: 0.05, blue: 0.07))
}

// MARK: - Install animation previews
//
// Three frames of the install timeline at instructive progress points.
// Pick a value in the *middle* of each phase rather than the boundaries so
// the visual state is unambiguous and you don't see a frame caught between
// transitions in the static preview.

#Preview("Install - intro push (mid)") {
    // 0.6 sits inside the push phase (0.425 → 0.850) — pill is partway
    // expanded, figures are mid-traverse to extremes, no label yet.
    let vm = PillViewModel()
    vm.phase = .installSpawning(progress: 0.60)
    return PillView(viewModel: vm)
        .frame(width: 260, height: 120)
        .background(Color(red: 0.05, green: 0.05, blue: 0.07))
}

#Preview("Install - intro hold (label fading in)") {
    // 0.93 sits inside the hold phase (0.850 → 1.0) — pill is full width,
    // figures at extremes, "compiling" label fading in.
    let vm = PillViewModel()
    vm.phase = .installSpawning(progress: 0.93)
    return PillView(viewModel: vm)
        .frame(width: 260, height: 120)
        .background(Color(red: 0.05, green: 0.05, blue: 0.07))
}

#Preview("Install - compiling 67%") {
    // Mid-sweep: rim has covered roughly two thirds of the capsule
    // perimeter, breathing label is centred, figures static.
    let vm = PillViewModel()
    vm.phase = .installCompiling(progress: 0.67)
    return PillView(viewModel: vm)
        .frame(width: 260, height: 120)
        .background(Color(red: 0.05, green: 0.05, blue: 0.07))
}

#Preview("Install - outro mid (bars cascading)") {
    // 0.45 — circle is halfway through its 141 → 47 traverse, bars are
    // mid-cascade right-to-left, rim opacity dropping, label nearly gone.
    let vm = PillViewModel()
    vm.phase = .installOutro(progress: 0.45)
    return PillView(viewModel: vm)
        .frame(width: 260, height: 120)
        .background(Color(red: 0.05, green: 0.05, blue: 0.07))
}

#Preview("Install - outro late (comet igniting)") {
    // 0.85 — past the comet-ignite threshold (0.654). Steady-state rim is
    // visible, brightness flash near peak, end-frame approaching.
    let vm = PillViewModel()
    vm.phase = .installOutro(progress: 0.85)
    return PillView(viewModel: vm)
        .frame(width: 260, height: 120)
        .background(Color(red: 0.05, green: 0.05, blue: 0.07))
}

// MARK: - Self-driving demo preview
//
// The static install previews above are useful for inspecting one specific
// frame, but they freeze the timeline — you can't actually watch the
// choreography play out. This wrapper drives the full intro → compile →
// outro loop using the same `PillViewModel` API the production
// `AppCoordinator` uses, so what you see in Xcode's Live Preview mode is
// exactly what ships at runtime.
//
// To use: open the "Install - full sequence (Live)" preview in Xcode's
// canvas and click the small ▶ play button at the bottom-right of the
// preview. The pill will loop the install animation indefinitely.

private struct InstallSequenceDemo: View {
    /// `@StateObject` (not `@ObservedObject`) so the view model survives
    /// preview re-renders. Without this the loop restarts whenever Xcode
    /// re-evaluates the body, which it does aggressively in live mode.
    @StateObject private var vm = PillViewModel()

    var body: some View {
        PillView(viewModel: vm)
            .task {
                // Continuously loop the install choreography. Each iteration:
                //   1. Idle rest beat (1.5s) — gives the eye somewhere to
                //      settle before the next cycle starts. Without this the
                //      restart reads as a glitch.
                //   2. Intro (2s) — figure spawn → push → label-in.
                //   3. Compile (8s simulated) — rim sweeps 0 → 1. Production
                //      uses real Core ML compile progress, typically 30-90s.
                //      8s here keeps the demo loop watchable.
                //   4. Outro (1.3s) — rim fade, circle traverse, bar cascade,
                //      comet ignite.
                //   5. Brief breath at .armed (1.5s) before restart.
                while !Task.isCancelled {
                    vm.phase = .idle
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if Task.isCancelled { break }

                    await vm.playInstallSpawn(duration: 2.0)
                    if Task.isCancelled { break }

                    // Drive rim progress 0 → 1 over 8s at ~60Hz. Step-by-step
                    // mirrors how AppCoordinator will drive setInstallProgress
                    // from the actual warm-up time.
                    let sweepStart = Date()
                    let sweepDur: TimeInterval = 8.0
                    while !Task.isCancelled {
                        let p = min(1.0, Date().timeIntervalSince(sweepStart) / sweepDur)
                        vm.setInstallProgress(p)
                        if p >= 1.0 { break }
                        try? await Task.sleep(nanoseconds: 16_000_000) // ~60Hz
                    }
                    if Task.isCancelled { break }

                    await vm.playInstallOutro(duration: 1.3)
                    if Task.isCancelled { break }

                    // Final rest in .armed (with the comet rim orbiting at
                    // its idle 4.4s period) before restarting.
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
            }
    }
}

#Preview("Install - full sequence (Live)") {
    InstallSequenceDemo()
        .frame(width: 260, height: 120)
        .background(Color(red: 0.05, green: 0.05, blue: 0.07))
}
