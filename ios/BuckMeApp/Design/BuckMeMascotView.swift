import SwiftUI

struct BuckMeMascotView: View {
    let mood: BuckMeMood
    var coinCount: Int = 1
    var size: CGFloat = 96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var lifted = false

    init(mood: BuckMeMood, coinCount: Int = 1, size: CGFloat = 96) {
        self.mood = mood
        self.coinCount = coinCount
        self.size = size
    }

    var body: some View {
        Canvas { context, bounds in
            context.scaleBy(x: bounds.width / 120, y: bounds.height / 120)
            drawMascot(in: context)
        }
        .frame(width: size, height: size)
        .scaleEffect(lifted ? 1.045 : 1, anchor: .bottom)
        .rotationEffect(.degrees(lifted ? -2 : 0), anchor: .bottom)
        .task(id: mood) {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 0.10)) { lifted = true }
            do { try await Task.sleep(for: .milliseconds(105)) } catch { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { lifted = false }
        }
        .accessibilityLabel(accessibilityMood)
    }

    private var accessibilityMood: String {
        switch mood {
        case .crying: return "小账房在掉眼泪"
        case .glum: return "小账房有点发愁"
        case .hopeful: return "小账房看到了希望"
        case .proud: return "小账房得意地笑了"
        case .shocked: return "小账房看傻了眼"
        case .celebrating: return "小账房正在庆祝"
        }
    }

    private func drawMascot(in ctx: GraphicsContext) {
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func ellipse(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x-rx, y: y-ry, width: rx*2, height: ry*2))
        }
        let iris = Color(hex: "#3B2066")
        func stroke(_ start: CGPoint, _ middle: CGPoint, _ end: CGPoint, _ color: Color, _ width: CGFloat) {
            var p = Path()
            p.move(to: start)
            p.addQuadCurve(to: end, control: middle)
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        let shadow = colorScheme == .dark ? Color.black.opacity(0.38) : BuckMeTheme.ink.opacity(0.14)
        ctx.fill(ellipse(60, 105, 34, 6), with: .color(shadow))
        var side = Path()
        side.move(to: pt(36, 22))
        side.addCurve(to: pt(47, 21), control1: pt(37, 16), control2: pt(45, 15))
        side.addLine(to: pt(44, 46))
        side.addCurve(to: pt(66, 41), control1: pt(49, 41), control2: pt(57, 39))
        side.addCurve(to: pt(85, 73), control1: pt(80, 44), control2: pt(88, 57))
        side.addCurve(to: pt(50, 98), control1: pt(82, 90), control2: pt(68, 100))
        side.addCurve(to: pt(28, 67), control1: pt(34, 96), control2: pt(25, 84))
        side.closeSubpath()
        ctx.fill(side, with: .linearGradient(Gradient(colors: [Color(hex: "#7C4CC4"), Color(hex: "#5C2CA8")]),
                                              startPoint: pt(18, 20), endPoint: pt(54, 104)))
        var face = Path()
        face.move(to: pt(42, 22))
        face.addCurve(to: pt(52, 22), control1: pt(43, 16), control2: pt(51, 16))
        face.addLine(to: pt(49, 46))
        face.addCurve(to: pt(71, 41), control1: pt(54, 41), control2: pt(62, 39))
        face.addCurve(to: pt(90, 73), control1: pt(85, 44), control2: pt(93, 57))
        face.addCurve(to: pt(56, 98), control1: pt(87, 90), control2: pt(73, 100))
        face.addCurve(to: pt(34, 67), control1: pt(40, 96), control2: pt(31, 84))
        face.closeSubpath()
        let lavender = Gradient(stops: [.init(color: Color(hex: "#D3B7F4"), location: 0),
                                       .init(color: Color(hex: "#B894E6"), location: 0.55),
                                       .init(color: Color(hex: "#946BD4"), location: 1)])
        ctx.fill(face, with: .linearGradient(lavender, startPoint: pt(20, 16), endPoint: pt(96, 104)))
        stroke(pt(45, 24), pt(44, 32), pt(42, 42), .white.opacity(0.55), 3)
        for eye in [pt(56, 66), pt(73, 69)] {
            let x = eye.x, y = eye.y
            if mood == .celebrating {
                stroke(pt(x-5, y+1), pt(x, y-7), pt(x+5, y+1), iris, 2.8)
            } else {
                ctx.fill(ellipse(x, y, 5.5, mood == .shocked ? 7.5 : 6.2), with: .color(.white))
                let pupil: CGFloat = mood == .shocked ? 1.6 : 2.5
                ctx.fill(ellipse(x+0.5, y+1, pupil, pupil), with: .color(iris))
            }
            if mood == .crying || mood == .glum {
                let tilt: CGFloat = mood == .crying && x > 60 ? -2 : 2
                stroke(pt(x-6, y-4), pt(x, y-4), pt(x+6, y-4+tilt), BuckMeTheme.purpleDark, 2.2)
            }
            if mood == .crying {
                var tear = Path()
                tear.move(to: pt(x-2, y+7))
                tear.addQuadCurve(to: pt(x-2, y+16), control: pt(x-8, y+16))
                tear.addQuadCurve(to: pt(x-2, y+7), control: pt(x+2, y+15))
                ctx.fill(tear, with: .color(Color(hex: "#7DD3FC")))
            }
        }
        switch mood {
        case .crying, .glum: stroke(pt(58, 84), pt(64, 77), pt(70, 84), iris, 2.6)
        case .hopeful: stroke(pt(58, 82), pt(64, 85), pt(71, 82), iris, 2.6)
        case .proud, .celebrating: stroke(pt(56, 80), pt(64, 92), pt(73, 81), iris, 2.8)
        case .shocked: ctx.fill(ellipse(64, 83, 3.6, 5), with: .color(iris))
        }
        for i in 0..<min(max(0, coinCount), 8) {
            let x: CGFloat = i.isMultiple(of: 2) ? 83 : 94
            let y: CGFloat = 98 - CGFloat(i / 2) * 3.8 - CGFloat(i % 2) * 4
            ctx.fill(ellipse(x, y+2, 8.5, 3.7), with: .color(Color(hex: "#C98A12")))
            ctx.fill(ellipse(x, y, 8.5, 3.7), with: .linearGradient(
                Gradient(colors: [Color(hex: "#FFE169"), Color(hex: "#E09F1F")]),
                startPoint: pt(x-5, y-3), endPoint: pt(x+6, y+3)))
            stroke(pt(x-4, y-1), pt(x-2, y-2), pt(x+1, y-2), .white.opacity(0.55), 0.8)
        }
    }
}
