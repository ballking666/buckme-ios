import CoreMotion
import SwiftUI

private final class VaultMotion: ObservableObject {
    private let manager = CMMotionManager()

    func setActive(_ active: Bool) {
        #if !targetEnvironment(simulator)
        if active && manager.isDeviceMotionAvailable {
            guard !manager.isDeviceMotionActive else { return }
            manager.deviceMotionUpdateInterval = 1.0 / 60
            manager.startDeviceMotionUpdates()
        } else {
            manager.stopDeviceMotionUpdates()
        }
        #endif
    }

    var slope: CGFloat {
        guard let roll = manager.deviceMotion?.attitude.roll else { return 0 }
        return CGFloat(sin(roll)) * 0.24
    }

    deinit { manager.stopDeviceMotionUpdates() }
}

struct LiquidVaultView: View {
    let progress: Double
    var enableTilt: Bool = true
    var height: CGFloat = 170

    @StateObject private var motion = VaultMotion()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    init(progress: Double, enableTilt: Bool = true, height: CGFloat = 170) {
        self.progress = progress
        self.enableTilt = enableTilt
        self.height = height
    }

    private var fraction: CGFloat { CGFloat(progress.isFinite ? min(1, max(0, progress)) : 0) }
    private var animate: Bool { !reduceMotion && scenePhase == .active && fraction > 0 && fraction < 1 }
    private var useMotion: Bool { animate && enableTilt }

    var body: some View {
        let glass = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let dark = colorScheme == .dark
        let glassColors = dark ? [Color(hex: "#21163A"), Color(hex: "#140D24")] :
            [Color(hex: "#F6EFFF"), Color(hex: "#E6D9F6")]
        let rear = dark ? [Color(hex: "#A17CE3"), Color(hex: "#653B9D")] :
            [Color(hex: "#E0BBFF"), Color(hex: "#A77BDE")]
        let front = [Color(hex: "#BC87EE"), BuckMeTheme.heroMid, BuckMeTheme.heroStart]
        TimelineView(.animation(minimumInterval: 1.0 / 120, paused: !animate)) { timeline in
            Canvas { context, size in
                let t = animate ? timeline.date.timeIntervalSinceReferenceDate : 0
                let phase = CGFloat(t.truncatingRemainder(dividingBy: 6) * .pi / 3)
                let tilt = useMotion ? motion.slope : 0
                for back in [true, false] {
                    let surface = wave(size: size, phase: phase, tilt: tilt, back: back)
                    context.fill(surface, with: .linearGradient(Gradient(colors: back ? rear : front),
                        startPoint: CGPoint(x: 0, y: (1-fraction)*size.height),
                        endPoint: CGPoint(x: size.width * 0.7, y: size.height)))
                    if !back && fraction > 0 {
                        var liquid = context
                        liquid.clip(to: surface)
                        drawBubbles(in: liquid, size: size, time: t)
                    }
                }
                var glint = Path()
                glint.move(to: CGPoint(x: 10, y: size.height * 0.71))
                glint.addLine(to: CGPoint(x: 10, y: 28))
                glint.addQuadCurve(to: CGPoint(x: 28, y: 9), control: CGPoint(x: 10, y: 11))
                context.stroke(glint, with: .linearGradient(Gradient(colors: [.white.opacity(0.76), .clear]),
                    startPoint: CGPoint(x: 10, y: 10), endPoint: CGPoint(x: 10, y: size.height * 0.75)),
                    style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                var ticks = Path()
                for i in 1...4 {
                    let y = size.height * CGFloat(i) / 5
                    ticks.move(to: CGPoint(x: size.width-22, y: y))
                    ticks.addLine(to: CGPoint(x: size.width-12, y: y))
                }
                context.stroke(ticks, with: .color(.white.opacity(0.62)), lineWidth: 1.2)
            }
        }
        .frame(height: height)
        .background(LinearGradient(colors: glassColors,
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(glass)
        .overlay(glass.strokeBorder(.white.opacity(dark ? 0.28 : 0.84), lineWidth: 2))
        .overlay(glass.strokeBorder(BuckMeTheme.purple.opacity(0.22), lineWidth: 0.75))
        .onAppear { motion.setActive(useMotion) }
        .onChange(of: useMotion) { _, active in motion.setActive(active) }
        .onDisappear { motion.setActive(false) }
        .accessibilityLabel("金库水位")
        .accessibilityValue("\(Int((fraction * 100).rounded()))%")
    }

    private func drawBubbles(in context: GraphicsContext, size: CGSize, time: TimeInterval) {
        for index in 0..<9 {
            let period = 3.5 + Double(index % 4)
            let rise = (time / period + Double(index) * 0.37).truncatingRemainder(dividingBy: 1)
            let x = size.width * CGFloat((index * 37 + 13) % 94) / 100 + CGFloat(sin(rise * .pi * 2)) * 2
            let y = size.height * (1 - CGFloat(rise) * fraction)
            let diameter = CGFloat(index % 3 + 2)
            let bubble = Path(ellipseIn: CGRect(x: x, y: y, width: diameter, height: diameter))
            context.fill(bubble, with: .color(.white.opacity(0.16 + sin(rise * .pi) * 0.32)))
        }
    }

    private func wave(size: CGSize, phase: CGFloat, tilt: CGFloat, back: Bool) -> Path {
        let w = size.width, h = size.height, level = h * (1 - fraction)
        let room = min(level, h-level)
        let amplitude = min(back ? 5 : 3.5, room * 0.27)
        let rise = max(-room*0.55, min(room*0.55, tilt*w/2))
        var path = Path()
        path.move(to: CGPoint(x: 0, y: h))
        for i in 0...80 {
            let x = CGFloat(i) / 80
            let angle = x * .pi * (back ? 2.2 : 3.2) + (back ? -phase : phase * 2)
            let y = level + (2*x-1) * rise + amplitude * sin(angle + (back ? 1.1 : 0))
            path.addLine(to: CGPoint(x: x*w, y: y))
        }
        path.addLine(to: CGPoint(x: w, y: h))
        path.closeSubpath()
        return path
    }
}
