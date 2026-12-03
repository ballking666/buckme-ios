import Foundation
import SwiftUI

extension Color {
    init(hex: String) {
        let rgb = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        self.init(.sRGB, red: Double((rgb >> 16) & 255) / 255,
                  green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

enum BuckMeTheme {
    static let purple = Color(hex: "#6228BA")
    static let purpleDark = Color(hex: "#5B28B5")
    static let purpleGlow = Color(hex: "#9B4CE8")
    static let canvas = Color(hex: "#F7F5F9")
    static let card = Color(hex: "#FAF9F7")
    static let stone = Color(hex: "#DCD9D0")
    static let border = Color(hex: "#E2DFE6")
    static let ink = Color(hex: "#2A2438")
    static let muted = Color(hex: "#7A7485")
    static let danger = Color(hex: "#C93B4B")
    static let success = Color(hex: "#1F8A5B")
}

enum BuckMeMood: String, CaseIterable {
    case crying, glum, hopeful, proud, shocked, celebrating
}

struct BuckMeLogoMark: View {
    var color: Color = BuckMeTheme.purple
    var size: CGFloat = 28

    var body: some View {
        Canvas { context, bounds in
            context.scaleBy(x: bounds.width / 64, y: bounds.height / 64)
            var p = Path()
            p.move(to: CGPoint(x: 23, y: 11))
            p.addCurve(to: CGPoint(x: 29, y: 14), control1: CGPoint(x: 25, y: 8), control2: CGPoint(x: 30, y: 9))
            p.addLine(to: CGPoint(x: 25, y: 32))
            p.addCurve(to: CGPoint(x: 39, y: 27), control1: CGPoint(x: 28, y: 28), control2: CGPoint(x: 33, y: 26))
            p.addCurve(to: CGPoint(x: 49, y: 45), control1: CGPoint(x: 47, y: 29), control2: CGPoint(x: 51, y: 37))
            p.addCurve(to: CGPoint(x: 30, y: 56), control1: CGPoint(x: 47, y: 53), control2: CGPoint(x: 39, y: 58))
            p.addCurve(to: CGPoint(x: 18, y: 37), control1: CGPoint(x: 21, y: 54), control2: CGPoint(x: 16, y: 46))
            p.closeSubpath()
            p.move(to: CGPoint(x: 34, y: 36))
            p.addCurve(to: CGPoint(x: 26, y: 42), control1: CGPoint(x: 30, y: 35), control2: CGPoint(x: 27, y: 38))
            p.addCurve(to: CGPoint(x: 32, y: 50), control1: CGPoint(x: 25, y: 46), control2: CGPoint(x: 28, y: 49))
            p.addCurve(to: CGPoint(x: 41, y: 44), control1: CGPoint(x: 36, y: 51), control2: CGPoint(x: 40, y: 48))
            p.addCurve(to: CGPoint(x: 34, y: 36), control1: CGPoint(x: 42, y: 40), control2: CGPoint(x: 39, y: 37))
            p.closeSubpath()
            context.fill(p, with: .color(color), style: FillStyle(eoFill: true))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("buckme")
    }
}

enum CurrencyFormat {
    static func yuan(_ cents: Int64, signed: Bool = false) -> String {
        let amount = cents.magnitude
        let sign = cents < 0 ? "-" : (signed && cents > 0 ? "+" : "")
        let fraction = amount % 100
        return "\(sign)¥\(amount / 100).\(fraction < 10 ? "0" : "")\(fraction)"
    }

    static func compactMilestone(_ cents: Int64) -> String {
        guard cents > 0, cents.isMultiple(of: 100_000) else { return yuan(cents) }
        return "¥\(cents / 100_000)K"
    }
}
