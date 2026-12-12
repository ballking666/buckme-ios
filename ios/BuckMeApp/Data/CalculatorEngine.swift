import Foundation

struct CalculatorEngine {
    var expression = ""

    private static func isOperator(_ c: Character) -> Bool { c == "+" || c == "-" }

    private var operandStart: String.Index {
        expression.lastIndex(where: Self.isOperator).map { expression.index(after: $0) } ?? expression.startIndex
    }

    mutating func inputDigit(_ d: String) {
        guard !d.isEmpty, d.utf8.allSatisfy({ (48...57).contains($0) }) else { return }
        let start = operandStart
        var operand = String(expression[start...])
        for character in d {
            if let dot = operand.firstIndex(of: ".") {
                guard operand.distance(from: dot, to: operand.endIndex) <= 2 else { break }
            } else if operand == "0" {
                operand = ""
            } else if operand.count >= 15 { break } // One digit past the largest valid whole amount.
            operand.append(character)
        }
        expression.replaceSubrange(start..., with: operand)
    }

    mutating func inputDot() {
        let operand = expression[operandStart...]
        guard !operand.contains(".") else { return }
        expression += operand.isEmpty ? "0." : "."
    }

    mutating func inputOperator(_ op: Character) {
        guard Self.isOperator(op) else { return }
        if expression.isEmpty { expression = "0" }
        if let last = expression.last, Self.isOperator(last) { expression.removeLast() }
        expression.append(op)
    }

    mutating func backspace() { if !expression.isEmpty { expression.removeLast() } }
    mutating func clear() { expression = "" }

    // Parse unsigned decimal text directly to cents. Reused by receipt OCR.
    static func cents(from text: Substring) -> Int64? {
        var units: Int64 = 0
        var fraction: Int64 = 0
        var places: Int?
        var sawDigit = false
        for byte in text.utf8 {
            if byte == 46 && places == nil { places = 0; continue }
            guard (48...57).contains(byte) else { return nil }
            let digit = Int64(byte - 48)
            sawDigit = true
            if let count = places {
                guard count < 2 else { return nil }
                fraction += digit * (count == 0 ? 10 : 1)
                places = count + 1
            } else {
                guard units <= (Int64.max - digit) / 10 else { return nil }
                units = units * 10 + digit
            }
        }
        guard sawDigit, units <= (Int64.max - fraction) / 100 else { return nil }
        let cents = units * 100 + fraction
        return cents <= LedgerAmount.maximum ? cents : nil
    }

    private var evaluated: Int64? {
        var remaining = expression[...]
        var total: Int64 = 0
        var subtract = remaining.first == "-"
        if subtract { remaining = remaining.dropFirst() }
        guard !remaining.isEmpty else { return nil }
        while !remaining.isEmpty {
            let end = remaining.firstIndex(where: Self.isOperator) ?? remaining.endIndex
            guard let cents = Self.cents(from: remaining[..<end]) else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(subtract ? -cents : cents)
            guard !overflow else { return nil }
            total = sum
            guard end < remaining.endIndex else { break }
            subtract = remaining[end] == "-"
            remaining = remaining[remaining.index(after: end)...]
        }
        return total.magnitude <= UInt64(LedgerAmount.maximum) ? total : nil
    }

    var isOutOfRange: Bool {
        !expression.isEmpty && !Self.isOperator(expression.last!) && evaluated == nil
    }

    var currentCents: Int64 { evaluated ?? 0 }
    var displayText: String { expression.isEmpty ? "0" : expression }

    @discardableResult
    mutating func evaluateInPlace() -> Int64? {
        guard let cents = evaluated else { return nil }
        let magnitude = cents.magnitude
        let fraction = magnitude % 100
        expression = (cents < 0 ? "-" : "") + String(magnitude / 100)
        if fraction > 0 {
            expression += fraction.isMultiple(of: 10) ? ".\(fraction / 10)" : ".\(fraction < 10 ? "0" : "")\(fraction)"
        }
        return cents
    }
}
