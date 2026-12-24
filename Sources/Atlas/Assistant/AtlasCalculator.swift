import Foundation

/// A deliberately small decimal grammar, never an expression evaluator or JS.
struct AtlasCalculator {
    private let input: [Character]
    private var offset = 0
    private static let invalid = AssistantError.api("Use numbers, parentheses, +, −, ×, ÷ and %. For example, (48 + 12) × 15%.")

    static func calculate(_ text: String) throws -> String {
        guard text.utf8.count <= 512 else { throw Self.invalid }
        var parser = AtlasCalculator(input: Array(text))
        let result = try parser.sum(depth: 0)
        parser.skipSpaces()
        guard parser.offset == parser.input.count, !result.isNaN else { throw Self.invalid }
        return NSDecimalNumber(decimal: result).stringValue
    }

    private mutating func skipSpaces() {
        while offset < input.count && input[offset].isWhitespace { offset += 1 }
    }

    private mutating func take(_ choices: String) -> Bool {
        skipSpaces()
        guard offset < input.count, choices.contains(input[offset]) else { return false }
        offset += 1
        return true
    }

    private mutating func sum(depth: Int) throws -> Decimal {
        var value = try product(depth: depth)
        while true {
            if take("+") { value += try product(depth: depth) }
            else if take("-−") { value -= try product(depth: depth) }
            else { return value }
        }
    }

    private mutating func product(depth: Int) throws -> Decimal {
        var value = try factor(depth: depth)
        while true {
            if take("*×") { value *= try factor(depth: depth) }
            else if take("/÷") {
                let divisor = try factor(depth: depth)
                guard divisor != 0 else { throw AssistantError.api("Can’t divide by zero.") }
                value /= divisor
            } else { return value }
        }
    }

    private mutating func factor(depth: Int) throws -> Decimal {
        guard depth < 24 else { throw Self.invalid }
        let negative = take("-−")
        if !negative { _ = take("+") }
        var value: Decimal
        if take("(") {
            value = try sum(depth: depth + 1)
            guard take(")") else { throw Self.invalid }
        } else {
            let begin = offset
            var point = false, digits = 0
            while offset < input.count {
                let char = input[offset]
                if char == "." && !point { point = true }
                else if char.isASCII && char.isNumber { digits += 1 }
                else { break }
                offset += 1
            }
            guard (1...32).contains(digits),
                  let number = Decimal(string: String(input[begin..<offset]), locale: Locale(identifier: "en_US_POSIX"))
            else { throw Self.invalid }
            value = number
        }
        if take("%") { value /= 100 }
        return negative ? -value : value
    }
}
