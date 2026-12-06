import Foundation

/// Arithmetic and unit conversions typed into the command bar. A bounded grammar of its own, never a shell,
/// JavaScript or `NSExpression`: `2+2`, `(3+4)*2^3`, `50*20%`, `12 miles to km`, `100 f in c`, `5gb to mib`.
enum QuickCalculation {
    /// The answer, as it is copied, or nil when the text is not a calculation.
    static func result(_ query: String) -> String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 256 else { return nil }
        if let converted = convert(text) { return converted }
        guard text.contains(where: { "+-*/^%()×÷".contains($0) }), text.contains(where: \.isNumber), !namesADay(text) else { return nil }
        let normalized = text.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
        var parser = Parser(Array(normalized))
        guard let value = parser.expression(), parser.atEnd, value.isFinite else { return nil }
        return format(value)
    }

    /// `2025-1-15` and `15/1/2025`: two short groups and a year at one end, joined without spaces by one sign. That is
    /// a day, and usually a file named after it, so no answer may stand above the matches.
    private static func namesADay(_ text: String) -> Bool {
        ["-", "/"].contains { (sign: Character) in
            let groups = text.split(separator: sign, omittingEmptySubsequences: false)
            guard groups.count == 3, groups.joined().allSatisfy({ ("0"..."9").contains($0) }) else { return false }
            let lengths = groups.map(\.count)
            return (1...2).contains(lengths[1])
                && (lengths[0] == 4 && (1...2).contains(lengths[2]) || (1...2).contains(lengths[0]) && lengths[2] == 4)
        }
    }

    static func format(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.maximumFractionDigits = 10
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        // -0 reads as a mistake.
        return formatter.string(from: NSNumber(value: value == 0 ? 0 : value)) ?? String(value)
    }

    // MARK: Conversions

    /// `<number> <unit> to|in <unit>`, the number and its unit with or without a space between them.
    private static func convert(_ text: String) -> String? {
        var parts = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        // "12mi" is "12 mi".
        if let first = parts.first, let split = splitNumber(first) { parts.replaceSubrange(0...0, with: [split.number, split.unit]) }
        guard parts.count == 4, ["to", "in", "as", "="].contains(parts[2]),
              let value = Double(parts[0].replacingOccurrences(of: ",", with: "")), value.isFinite,
              let from = unit(parts[1]), let to = unit(parts[3]), type(of: from) == type(of: to) else { return nil }
        let converted = Measurement(value: value, unit: from).converted(to: to).value
        guard converted.isFinite else { return nil }
        return "\(format(converted)) \(parts[3])"
    }

    private static func splitNumber(_ token: String) -> (number: String, unit: String)? {
        guard let index = token.firstIndex(where: { !($0.isNumber || $0 == "." || $0 == "," || $0 == "-") }),
              index != token.startIndex else { return nil }
        return (String(token[..<index]), String(token[index...]))
    }

    private static func unit(_ name: String) -> Dimension? {
        var name = name
        if name.hasPrefix("°") { name.removeFirst() }
        return units[name]
    }

    private static let units: [String: Dimension] = {
        var table: [String: Dimension] = [:]
        func add(_ unit: Dimension, _ names: String...) { for name in names { table[name] = unit } }
        add(UnitLength.millimeters, "mm", "millimeter", "millimeters", "millimetre", "millimetres")
        add(UnitLength.centimeters, "cm", "centimeter", "centimeters", "centimetre", "centimetres")
        add(UnitLength.meters, "m", "meter", "meters", "metre", "metres")
        add(UnitLength.kilometers, "km", "kilometer", "kilometers", "kilometre", "kilometres")
        add(UnitLength.inches, "in", "inch", "inches", "\"")
        add(UnitLength.feet, "ft", "foot", "feet", "'")
        add(UnitLength.yards, "yd", "yard", "yards")
        add(UnitLength.miles, "mi", "mile", "miles")
        add(UnitLength.nauticalMiles, "nmi", "nautical")
        add(UnitMass.milligrams, "mg", "milligram", "milligrams")
        add(UnitMass.grams, "g", "gram", "grams")
        add(UnitMass.kilograms, "kg", "kilogram", "kilograms", "kilo", "kilos")
        add(UnitMass.metricTons, "t", "tonne", "tonnes")
        add(UnitMass.ounces, "oz", "ounce", "ounces")
        add(UnitMass.pounds, "lb", "lbs", "pound", "pounds")
        add(UnitMass.stones, "st", "stone", "stones")
        add(UnitTemperature.celsius, "c", "celsius")
        add(UnitTemperature.fahrenheit, "f", "fahrenheit")
        add(UnitTemperature.kelvin, "k", "kelvin")
        add(UnitDuration.milliseconds, "ms", "millisecond", "milliseconds")
        add(UnitDuration.seconds, "s", "sec", "secs", "second", "seconds")
        add(UnitDuration.minutes, "min", "mins", "minute", "minutes")
        add(UnitDuration.hours, "h", "hr", "hrs", "hour", "hours")
        add(UnitVolume.milliliters, "ml", "milliliter", "milliliters", "millilitre", "millilitres")
        add(UnitVolume.liters, "l", "liter", "liters", "litre", "litres")
        add(UnitVolume.gallons, "gal", "gallon", "gallons")
        add(UnitVolume.fluidOunces, "floz")
        add(UnitVolume.cups, "cup", "cups")
        // Foundation rounds km/h to 0.277778 m/s; the exact factor keeps conversions to mph right.
        add(UnitSpeed(symbol: "km/h", converter: UnitConverterLinear(coefficient: 1_000.0 / 3_600)), "kmh", "km/h", "kph")
        add(UnitSpeed.milesPerHour, "mph")
        add(UnitSpeed.metersPerSecond, "m/s", "mps")
        add(UnitSpeed.knots, "kn", "knot", "knots")
        add(UnitArea.squareMeters, "m2", "m²", "sqm")
        add(UnitArea.squareFeet, "ft2", "ft²", "sqft")
        add(UnitArea.hectares, "ha", "hectare", "hectares")
        add(UnitArea.acres, "acre", "acres")
        add(UnitInformationStorage.bytes, "b", "byte", "bytes")
        add(UnitInformationStorage.kilobytes, "kb")
        add(UnitInformationStorage.megabytes, "mb")
        add(UnitInformationStorage.gigabytes, "gb")
        add(UnitInformationStorage.terabytes, "tb")
        add(UnitInformationStorage.kibibytes, "kib")
        add(UnitInformationStorage.mebibytes, "mib")
        add(UnitInformationStorage.gibibytes, "gib")
        add(UnitInformationStorage.tebibytes, "tib")
        return table
    }()

    // MARK: Arithmetic

    private struct Parser {
        let input: [Character]
        var index = 0
        var depth = 0
        init(_ input: [Character]) { self.input = input }

        mutating func skip() { while index < input.count, input[index].isWhitespace { index += 1 } }
        var atEnd: Bool { mutating get { skip(); return index == input.count } }

        mutating func take(_ token: Character) -> Bool {
            skip()
            guard index < input.count, input[index] == token else { return false }
            index += 1
            return true
        }

        mutating func expression() -> Double? {
            guard var value = product() else { return nil }
            while true {
                if take("+") { guard let next = product() else { return nil }; value += next }
                else if take("-") { guard let next = product() else { return nil }; value -= next }
                else { return value }
            }
        }

        mutating func product() -> Double? {
            guard var value = unary() else { return nil }
            while true {
                if take("*") { guard let next = unary() else { return nil }; value *= next }
                else if take("/") { guard let next = unary(), next != 0 else { return nil }; value /= next }
                else { return value }
            }
        }

        mutating func unary() -> Double? {
            depth += 1; defer { depth -= 1 }
            guard depth <= 32 else { return nil }
            if take("-") { return unary().map { -$0 } }
            if take("+") { return unary() }
            return power()
        }

        mutating func power() -> Double? {
            guard var value = atom() else { return nil }
            if take("%") { value /= 100 }
            if take("^") { guard let exponent = unary() else { return nil }; value = pow(value, exponent) }
            return value
        }

        mutating func atom() -> Double? {
            depth += 1; defer { depth -= 1 }
            guard depth <= 32 else { return nil }
            if take("(") { guard let value = expression(), take(")") else { return nil }; return value }
            skip()
            let start = index
            while index < input.count, input[index].isASCII, input[index].isNumber || input[index] == "." { index += 1 }
            // No written number starts with a spare zero. `01` belongs to a date or a file name.
            if index - start > 1, input[start] == "0", input[start + 1] != "." { return nil }
            return Double(String(input[start..<index]))
        }
    }
}
