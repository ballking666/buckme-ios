import Foundation
import SwiftUI
import UIKit

extension Color {
    init(hex: String) {
        let rgb = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        self.init(.sRGB, red: Double((rgb >> 16) & 255) / 255,
                  green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

enum BuckMeTheme {
    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let canvas = adaptive(0xF4F1FA, 0x0D0916)
    static let card = adaptive(0xFCFBFE, 0x181227)
    static let cardElevated = adaptive(0xFFFFFF, 0x221A36)
    static let stone = adaptive(0xDDD8E8, 0x2D2345)
    static let border = adaptive(0xE5DFF0, 0x33274F)
    static let ink = adaptive(0x1F1733, 0xF5F1FC)
    static let muted = adaptive(0x706684, 0xA59AB8)
    static let purple = adaptive(0x6228BA, 0x8D52F0)
    static let purpleDark = adaptive(0x4F1FA0, 0xC79EFF)
    static let purpleGlow = adaptive(0x9B4CE8, 0xB47CFF)
    static let keypadKey = adaptive(0xFFFFFF, 0x201834)
    static let keypadOperator = adaptive(0xEFE9FA, 0x2D214A)
    static let danger = adaptive(0xAB2944, 0xFF91A5)
    static let success = adaptive(0x176C4B, 0x77DDB0)

    static let heroStart = Color(hex: "#4E1DA3")
    static let heroMid = Color(hex: "#6928CA")
    static let heroEnd = Color(hex: "#9344E8")
    static let heroGradient = LinearGradient(stops: [
        .init(color: heroStart, location: 0), .init(color: heroMid, location: 0.40),
        .init(color: heroEnd, location: 0.67), .init(color: heroMid, location: 0.87),
        .init(color: heroStart, location: 1)
    ], startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct BuckMeHeroCard<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .foregroundStyle(.white)
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .bottomTrailing) {
                BuckMeLogoMark(color: .white.opacity(0.08), size: 116)
                    .offset(x: 17, y: 17).accessibilityHidden(true)
            }
            .background {
                Canvas { context, size in
                    var lines = Path()
                    for x in stride(from: CGFloat(0), through: size.width * 0.68, by: 7) {
                        lines.move(to: CGPoint(x: x, y: 0))
                        lines.addLine(to: CGPoint(x: x - 72, y: 100))
                    }
                    context.stroke(lines, with: .linearGradient(Gradient(colors: [.white.opacity(0.14), .clear]),
                        startPoint: .zero, endPoint: CGPoint(x: size.width * 0.35, y: 90)), lineWidth: 0.75)
                }
                .accessibilityHidden(true)
            }
            .background(BuckMeTheme.heroGradient)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.45)).allowsHitTesting(false) }
            .overlay { shape.inset(by: 3).strokeBorder(.white.opacity(0.20), lineWidth: 0.75).allowsHitTesting(false) }
            .shadow(color: BuckMeTheme.heroStart.opacity(0.22), radius: 7, y: 4)
    }
}

struct BuckMeHeroMeter: View {
    let value: Double
    var color: Color = .white

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.24))
                Capsule().fill(color)
                    .frame(width: geometry.size.width * CGFloat(min(1, max(0, value))))
                    .shadow(color: color.opacity(0.45), radius: 2)
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

extension View {
    func buckMeHeroCapsule() -> some View {
        padding(.horizontal, 9).padding(.vertical, 5)
            .background(BuckMeTheme.heroStart.opacity(0.54), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(0.27), lineWidth: 0.75).allowsHitTesting(false) }
    }
}

struct BuckMePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.72),
                       value: configuration.isPressed)
    }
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

    static func groupedYuan(_ cents: Int64, signed: Bool = false) -> String {
        let amount = cents.magnitude
        let units = String(amount / 100)
        let count = units.count
        var result = cents < 0 ? "-¥" : (signed && cents > 0 ? "+¥" : "¥")
        for (index, digit) in units.enumerated() {
            if index > 0 && (count - index).isMultiple(of: 3) { result.append(",") }
            result.append(digit)
        }
        let fraction = amount % 100
        return result + (fraction < 10 ? ".0" : ".") + String(fraction)
    }

    static func shortYuan(_ cents: Int64) -> String {
        let amount = groupedYuan(cents)
        return cents.isMultiple(of: 100) ? String(amount.dropLast(3)) : amount
    }

    static func compactMilestone(_ cents: Int64) -> String {
        guard cents > 0, cents.isMultiple(of: 100_000) else { return yuan(cents) }
        return "¥\(cents / 100_000)K"
    }
}
