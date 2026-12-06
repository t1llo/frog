import Foundation

/// A parsed TOML value produced by `LegacyTOMLReader` for one-time migration from `config.toml`.
enum TOMLValue: Sendable, Equatable {
    case string(String)
    case integer(Int)
    case float(Double)
    case bool(Bool)
    case array([TOMLValue])
    case table([String: TOMLValue])

    var stringValue: String? {
        if case .string(let v) = self { return v }
        return nil
    }

    var intValue: Int? {
        if case .integer(let v) = self { return v }
        return nil
    }

    /// Accepts both TOML floats and integers (for keys like `transparency = 0` or `auto-hide-seconds = 10`).
    var doubleValue: Double? {
        switch self {
        case .float(let v): v
        case .integer(let v): Double(v)
        default: nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }

    var arrayValue: [TOMLValue]? {
        if case .array(let v) = self { return v }
        return nil
    }

    var tableValue: [String: TOMLValue]? {
        if case .table(let v) = self { return v }
        return nil
    }

    var stringArray: [String]? {
        guard case .array(let items) = self else { return nil }
        return items.compactMap(\.stringValue)
    }

    func value(at path: [String]) -> TOMLValue? {
        var current: TOMLValue = self
        for segment in path {
            guard case .table(let dict) = current, let next = dict[segment] else { return nil }
            current = next
        }
        return current
    }
}

/// Zero-dependency, resilient TOML reader used only for one-time migration of the old app's `config.toml`.
///
/// Supports `[table]`, dotted/nested tables `[a.b]`, dotted keys `a.b = 1`, `[[array]]` tables, inline tables `{...}`,
/// single- and multi-line arrays `[...]`, basic/literal/multiline strings, ints/floats/bools, and `#` comments.
/// Malformed lines are skipped rather than failing the whole import.
struct LegacyTOMLReader {
    private enum ParseError: Error { case syntax }

    private let bytes: [UInt8]
    private var index = 0
    private var root: [String: TOMLValue] = [:]
    private var currentTable: [String] = []

    static func parse(_ text: String) -> [String: TOMLValue] {
        var reader = LegacyTOMLReader(bytes: Array(text.utf8))
        reader.run()
        return reader.root
    }

    private init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    // MARK: Top-level loop

    private mutating func run() {
        // Strip UTF-8 BOM if present.
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
        while index < bytes.count {
            skipHorizontalSpace()
            if atLineEnd {
                consumeNewline()
                continue
            }
            if peek == UInt8(ascii: "#") {
                skipToNextLine()
                continue
            }
            let lineStart = index
            do {
                if peek == UInt8(ascii: "[") {
                    try parseHeader()
                } else {
                    try parsePair()
                }
                consumeNewline()
            } catch {
                // Resilient: discard only the damaged line and keep parsing subsequent lines.
                index = lineStart
                skipToNextLine()
            }
        }
    }

    // MARK: Headers and pairs

    private mutating func parseHeader() throws {
        index += 1 // '['
        let isArrayTable = peek == UInt8(ascii: "[")
        if isArrayTable { index += 1 }
        let path = try parseKeyPath()
        guard !path.isEmpty else { throw ParseError.syntax }
        skipHorizontalSpace()
        guard peek == UInt8(ascii: "]") else { throw ParseError.syntax }
        index += 1
        if isArrayTable {
            guard peek == UInt8(ascii: "]") else { throw ParseError.syntax }
            index += 1
        }
        try consumeLineRemainder()
        if isArrayTable {
            Self.appendTable(at: path, into: &root)
        } else {
            Self.ensureTable(at: path, into: &root)
        }
        currentTable = path
    }

    private mutating func parsePair() throws {
        let keyPath = try parseKeyPath()
        guard !keyPath.isEmpty else { throw ParseError.syntax }
        skipHorizontalSpace()
        guard peek == UInt8(ascii: "=") else { throw ParseError.syntax }
        index += 1
        skipHorizontalSpace()
        guard !atLineEnd, peek != UInt8(ascii: "#") else { throw ParseError.syntax }
        let value = try parseValue()
        try consumeLineRemainder()
        Self.insert(value: value, at: currentTable + keyPath, into: &root)
    }

    private mutating func consumeLineRemainder() throws {
        skipHorizontalSpace()
        if peek == UInt8(ascii: "#") { skipComment() }
        guard atLineEnd else { throw ParseError.syntax }
    }

    private mutating func parseKeyPath() throws -> [String] {
        var path: [String] = []
        while true {
            skipHorizontalSpace()
            path.append(try parseKey())
            skipHorizontalSpace()
            if peek == UInt8(ascii: ".") {
                index += 1
                continue
            }
            break
        }
        return path
    }

    private mutating func parseKey() throws -> String {
        guard let byte = peek else { throw ParseError.syntax }
        switch byte {
        case UInt8(ascii: "\""): return try parseBasicString()
        case UInt8(ascii: "'"): return try parseLiteralString()
        default:
            let start = index
            while let b = peek, Self.isBareKeyByte(b) { index += 1 }
            guard index > start else { throw ParseError.syntax }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }
    }

    private static func isBareKeyByte(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
            || (0x30...0x39).contains(byte) || byte == 0x5F || byte == 0x2D
    }

    // MARK: Values

    private mutating func parseValue() throws -> TOMLValue {
        guard let byte = peek else { throw ParseError.syntax }
        switch byte {
        case UInt8(ascii: "\""):
            return .string(try startsWith("\"\"\"") ? parseMultilineBasicString() : parseBasicString())
        case UInt8(ascii: "'"):
            return .string(try startsWith("'''") ? parseMultilineLiteralString() : parseLiteralString())
        case UInt8(ascii: "["):
            return try parseArray()
        case UInt8(ascii: "{"):
            return try parseInlineTable()
        case UInt8(ascii: "t"):
            if startsWithWord("true") { index += 4; return .bool(true) }
            return try parseNumber()
        case UInt8(ascii: "f"):
            if startsWithWord("false") { index += 5; return .bool(false) }
            return try parseNumber()
        default:
            return try parseNumber()
        }
    }

    private mutating func parseArray() throws -> TOMLValue {
        index += 1 // '['
        var items: [TOMLValue] = []
        while true {
            skipArrayWhitespaceAndComments()
            if peek == UInt8(ascii: "]") {
                index += 1
                return .array(items)
            }
            guard peek != nil else { throw ParseError.syntax }
            items.append(try parseValue())
            skipArrayWhitespaceAndComments()
            if peek == UInt8(ascii: ",") {
                index += 1
                continue
            }
            if peek == UInt8(ascii: "]") {
                index += 1
                return .array(items)
            }
            throw ParseError.syntax
        }
    }

    private mutating func parseInlineTable() throws -> TOMLValue {
        index += 1 // '{'
        var table: [String: TOMLValue] = [:]
        skipHorizontalSpace()
        if peek == UInt8(ascii: "}") {
            index += 1
            return .table(table)
        }
        while true {
            skipHorizontalSpace()
            if peek == UInt8(ascii: "}") {
                // Be forgiving of a trailing comma in hand-edited inline tables.
                index += 1
                return .table(table)
            }
            guard !atLineEnd else { throw ParseError.syntax }
            let keyPath = try parseKeyPath()
            skipHorizontalSpace()
            guard peek == UInt8(ascii: "=") else { throw ParseError.syntax }
            index += 1
            skipHorizontalSpace()
            guard !atLineEnd, peek != UInt8(ascii: "#") else { throw ParseError.syntax }
            let val = try parseValue()
            Self.insert(value: val, at: keyPath, into: &table)
            skipHorizontalSpace()
            if peek == UInt8(ascii: ",") {
                index += 1
                continue
            }
            if peek == UInt8(ascii: "}") {
                index += 1
                return .table(table)
            }
            throw ParseError.syntax
        }
    }

    private mutating func parseNumber() throws -> TOMLValue {
        let start = index
        while let b = peek,
              Self.isBareKeyByte(b) || b == UInt8(ascii: "+") || b == UInt8(ascii: ".") || b == UInt8(ascii: ":") {
            index += 1
        }
        let token = String(decoding: bytes[start..<index], as: UTF8.self)
        guard !token.isEmpty else { throw ParseError.syntax }
        switch token {
        case "inf", "+inf": return .float(.infinity)
        case "-inf": return .float(-.infinity)
        case "nan", "+nan", "-nan": return .float(.nan)
        default: break
        }
        for (prefix, radix) in [("0x", 16), ("0o", 8), ("0b", 2)] where token.hasPrefix(prefix) {
            let digits = String(token.dropFirst(2))
            guard Self.validUnderscores(digits),
                  let value = Int(digits.replacingOccurrences(of: "_", with: ""), radix: radix) else {
                throw ParseError.syntax
            }
            return .integer(value)
        }
        let cleaned = token.replacingOccurrences(of: "_", with: "")
        if !token.contains("."), !token.contains("e"), !token.contains("E"),
           Self.validNumberUnderscores(token),
           let intVal = Int(cleaned) {
            return .integer(intVal)
        }
        if (token.contains(".") || token.contains("e") || token.contains("E")),
           !token.contains(":"),
           Self.validNumberUnderscores(token),
           let doubleVal = Double(cleaned), doubleVal.isFinite {
            return .float(doubleVal)
        }
        throw ParseError.syntax
    }

    private static func validUnderscores(_ digits: String) -> Bool {
        !digits.isEmpty && !digits.hasPrefix("_") && !digits.hasSuffix("_") && !digits.contains("__")
    }

    private static func validNumberUnderscores(_ token: String) -> Bool {
        !token.hasPrefix("_") && !token.hasSuffix("_") && !token.contains("__")
            && !token.contains("._") && !token.contains("_.")
    }

    // MARK: Strings

    private mutating func parseBasicString() throws -> String {
        index += 1 // '"'
        var out: [UInt8] = []
        while true {
            guard let byte = peek, byte != 0x0A, byte != 0x0D else { throw ParseError.syntax }
            index += 1
            switch byte {
            case UInt8(ascii: "\""): return String(decoding: out, as: UTF8.self)
            case UInt8(ascii: "\\"): out += try parseEscape()
            default: out.append(byte)
            }
        }
    }

    private mutating func parseLiteralString() throws -> String {
        index += 1 // '\''
        let start = index
        while true {
            guard let byte = peek, byte != 0x0A, byte != 0x0D else { throw ParseError.syntax }
            if byte == UInt8(ascii: "'") {
                let text = String(decoding: bytes[start..<index], as: UTF8.self)
                index += 1
                return text
            }
            index += 1
        }
    }

    private mutating func parseMultilineBasicString() throws -> String {
        index += 3 // '"""'
        skipFirstNewline()
        var out: [UInt8] = []
        while true {
            guard let byte = peek else { throw ParseError.syntax }
            if byte == UInt8(ascii: "\""), startsWith("\"\"\"") {
                let quotes = countRepeated(UInt8(ascii: "\""))
                guard quotes <= 5 else { throw ParseError.syntax }
                out += Array(repeating: UInt8(ascii: "\""), count: quotes - 3)
                index += quotes
                return String(decoding: out, as: UTF8.self)
            }
            if byte == UInt8(ascii: "\\") {
                index += 1
                if trimLineEndingBackslash() { continue }
                out += try parseEscape()
                continue
            }
            if byte == 0x0D, index + 1 < bytes.count, bytes[index + 1] == 0x0A {
                index += 2
                out.append(0x0A)
                continue
            }
            out.append(byte)
            index += 1
        }
    }

    private mutating func parseMultilineLiteralString() throws -> String {
        index += 3 // "'''"
        skipFirstNewline()
        var out: [UInt8] = []
        while true {
            guard let byte = peek else { throw ParseError.syntax }
            if byte == UInt8(ascii: "'"), startsWith("'''") {
                let quotes = countRepeated(UInt8(ascii: "'"))
                guard quotes <= 5 else { throw ParseError.syntax }
                out += Array(repeating: UInt8(ascii: "'"), count: quotes - 3)
                index += quotes
                return String(decoding: out, as: UTF8.self)
            }
            if byte == 0x0D, index + 1 < bytes.count, bytes[index + 1] == 0x0A {
                index += 2
                out.append(0x0A)
                continue
            }
            out.append(byte)
            index += 1
        }
    }

    private mutating func parseEscape() throws -> [UInt8] {
        guard let byte = peek else { throw ParseError.syntax }
        index += 1
        switch byte {
        case UInt8(ascii: "b"): return [0x08]
        case UInt8(ascii: "t"): return [0x09]
        case UInt8(ascii: "n"): return [0x0A]
        case UInt8(ascii: "f"): return [0x0C]
        case UInt8(ascii: "r"): return [0x0D]
        case UInt8(ascii: "\""): return [0x22]
        case UInt8(ascii: "\\"): return [0x5C]
        case UInt8(ascii: "u"), UInt8(ascii: "U"):
            let count = byte == UInt8(ascii: "u") ? 4 : 8
            guard index + count <= bytes.count,
                  let code = UInt32(String(decoding: bytes[index..<(index + count)], as: UTF8.self), radix: 16),
                  let scalar = Unicode.Scalar(code) else {
                throw ParseError.syntax
            }
            index += count
            return Array(String(scalar).utf8)
        default:
            throw ParseError.syntax
        }
    }

    private mutating func skipFirstNewline() {
        if peek == 0x0A {
            index += 1
        } else if peek == 0x0D, index + 1 < bytes.count, bytes[index + 1] == 0x0A {
            index += 2
        }
    }

    private func countRepeated(_ byte: UInt8) -> Int {
        var count = 0
        while index + count < bytes.count, bytes[index + count] == byte { count += 1 }
        return count
    }

    private mutating func trimLineEndingBackslash() -> Bool {
        var probe = index
        while probe < bytes.count, bytes[probe] == 0x20 || bytes[probe] == 0x09 { probe += 1 }
        guard probe < bytes.count, bytes[probe] == 0x0A || bytes[probe] == 0x0D else { return false }
        index = probe
        while let byte = peek, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
            index += 1
        }
        return true
    }

    // MARK: Tree mutations

    private static func insert(value: TOMLValue, at path: [String], into table: inout [String: TOMLValue]) {
        guard let head = path.first else { return }
        if path.count == 1 {
            table[head] = value
            return
        }
        let tail = Array(path.dropFirst())
        switch table[head] {
        case .table(var sub):
            insert(value: value, at: tail, into: &sub)
            table[head] = .table(sub)
        case .array(var items) where !items.isEmpty:
            if case .table(var last) = items[items.count - 1] {
                insert(value: value, at: tail, into: &last)
                items[items.count - 1] = .table(last)
                table[head] = .array(items)
            } else {
                var sub: [String: TOMLValue] = [:]
                insert(value: value, at: tail, into: &sub)
                table[head] = .table(sub)
            }
        default:
            var sub: [String: TOMLValue] = [:]
            insert(value: value, at: tail, into: &sub)
            table[head] = .table(sub)
        }
    }

    private static func ensureTable(at path: [String], into table: inout [String: TOMLValue]) {
        guard let head = path.first else { return }
        if path.count == 1 {
            if case .table = table[head] { return }
            if case .array(let items) = table[head], !items.isEmpty { return }
            table[head] = .table([:])
            return
        }
        let tail = Array(path.dropFirst())
        switch table[head] {
        case .table(var sub):
            ensureTable(at: tail, into: &sub)
            table[head] = .table(sub)
        case .array(var items) where !items.isEmpty:
            if case .table(var last) = items[items.count - 1] {
                ensureTable(at: tail, into: &last)
                items[items.count - 1] = .table(last)
                table[head] = .array(items)
            } else {
                var sub: [String: TOMLValue] = [:]
                ensureTable(at: tail, into: &sub)
                table[head] = .table(sub)
            }
        default:
            var sub: [String: TOMLValue] = [:]
            ensureTable(at: tail, into: &sub)
            table[head] = .table(sub)
        }
    }

    private static func appendTable(at path: [String], into table: inout [String: TOMLValue]) {
        guard let head = path.first else { return }
        if path.count == 1 {
            if case .array(var items) = table[head] {
                items.append(.table([:]))
                table[head] = .array(items)
            } else {
                table[head] = .array([.table([:])])
            }
            return
        }
        let tail = Array(path.dropFirst())
        switch table[head] {
        case .table(var sub):
            appendTable(at: tail, into: &sub)
            table[head] = .table(sub)
        case .array(var items) where !items.isEmpty:
            if case .table(var last) = items[items.count - 1] {
                appendTable(at: tail, into: &last)
                items[items.count - 1] = .table(last)
                table[head] = .array(items)
            } else {
                var sub: [String: TOMLValue] = [:]
                appendTable(at: tail, into: &sub)
                table[head] = .table(sub)
            }
        default:
            var sub: [String: TOMLValue] = [:]
            appendTable(at: tail, into: &sub)
            table[head] = .table(sub)
        }
    }

    // MARK: Scanning helpers

    private var peek: UInt8? { index < bytes.count ? bytes[index] : nil }
    private var atLineEnd: Bool { peek == nil || peek == 0x0A || peek == 0x0D }

    private func startsWith(_ text: String) -> Bool {
        let probe = Array(text.utf8)
        guard index + probe.count <= bytes.count else { return false }
        for offset in 0..<probe.count where bytes[index + offset] != probe[offset] { return false }
        return true
    }

    private func startsWithWord(_ word: String) -> Bool {
        guard startsWith(word) else { return false }
        let end = index + word.utf8.count
        return end >= bytes.count || !Self.isBareKeyByte(bytes[end])
    }

    private mutating func skipHorizontalSpace() {
        while let b = peek, b == 0x20 || b == 0x09 { index += 1 }
    }

    private mutating func skipComment() {
        while let b = peek, b != 0x0A, b != 0x0D { index += 1 }
    }

    private mutating func consumeNewline() {
        if peek == 0x0D {
            index += 1
            if peek == 0x0A { index += 1 }
        } else if peek == 0x0A {
            index += 1
        }
    }

    private mutating func skipToNextLine() {
        while let b = peek, b != 0x0A, b != 0x0D { index += 1 }
        consumeNewline()
    }

    private mutating func skipArrayWhitespaceAndComments() {
        while true {
            skipHorizontalSpace()
            if peek == UInt8(ascii: "#") { skipComment() }
            if peek == 0x0A || peek == 0x0D {
                consumeNewline()
                continue
            }
            return
        }
    }
}
