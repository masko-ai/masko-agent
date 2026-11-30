import Darwin

/// The hook payload as hook-sender needs it: parsed once, edited, written
/// back. A string value keeps its JSON text (escapes included) and a number
/// its digits, so what hook-sender does not touch reaches Masko unchanged.
///
/// Performance: hook-sender used Foundation only for JSONSerialization and a
/// few file reads, and starting Foundation was more than half of what an
/// event cost. The agent waits for this process on every synchronous hook.
/// String values are checked but not decoded, and runs of plain text are
/// copied in one piece.
///
/// It reads what JSONSerialization reads in an agent's payload: UTF-8 (a
/// byte order mark is skipped), a trailing comma before `}` or `]`, the
/// first of two equal keys, at most 512 nested containers, no number that
/// overflows a double. It refuses UTF-16 and UTF-32 payloads, which no agent
/// sends.
indirect enum HookJSON {
    /// Keys are decoded UTF-8.
    case object([(key: [UInt8], value: HookJSON)])
    case array([HookJSON])
    /// The JSON text between the quotes, escapes included.
    case string([UInt8])
    case number([UInt8])
    case bool(Bool)
    case null

    /// The value of `key` in an object.
    subscript(key: String) -> HookJSON? {
        guard case .object(let members) = self else { return nil }
        let bytes = Array(key.utf8)
        return members.first { $0.key == bytes }?.value
    }

    /// Sets `key` in an object, in place of its value when it has one.
    mutating func set(_ key: String, _ value: HookJSON) {
        guard case .object(var members) = self else { return }
        let bytes = Array(key.utf8)
        if let index = members.firstIndex(where: { $0.key == bytes }) {
            members[index].value = value
        } else {
            members.append((bytes, value))
        }
        self = .object(members)
    }

    var stringValue: String? {
        guard case .string(let text) = self else { return nil }
        let decoded = (text + [UInt8(ascii: "\""), 0]).withUnsafeBufferPointer { buffer -> [UInt8]? in
            var reader = Reader(base: buffer.baseAddress!, count: buffer.count - 1)
            return reader.stringBody(decoding: true)
        }
        return decoded.map { String(decoding: $0, as: UTF8.self) }
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    static func string(_ value: String) -> HookJSON {
        var text: [UInt8] = []
        appendEscaped(Array(value.utf8), to: &text)
        return .string(text)
    }

    static func integer(_ value: Int) -> HookJSON { .number(Array(String(value).utf8)) }

    // MARK: Reading

    static func parse(_ input: [UInt8]) -> HookJSON? {
        // A raw zero byte is never valid JSON. Without one, the input can be
        // checked as UTF-8 in one pass: a byte above 0x7F is valid only
        // inside a string, so this is the check strings need.
        guard input.withUnsafeBytes({ memchr($0.baseAddress, 0, $0.count) }) == nil else { return nil }
        let terminated = input + [0]
        return terminated.withUnsafeBufferPointer { buffer -> HookJSON? in
            let text = UnsafeRawPointer(buffer.baseAddress!).assumingMemoryBound(to: CChar.self)
            guard String(validatingCString: text) != nil else { return nil }
            var reader = Reader(base: buffer.baseAddress!, count: input.count)
            if input.starts(with: [0xEF, 0xBB, 0xBF]) { reader.index = 3 }
            reader.skipWhitespace()
            guard let value = reader.value(depth: 0) else { return nil }
            reader.skipWhitespace()
            return reader.index == input.count ? value : nil
        }
    }

    /// 1 for a byte that ends a run of plain string text: a quote, a
    /// backslash or a control character.
    private static let stringStops: UnsafePointer<UInt8> = stopTable([0x22, 0x5C])
    /// Also a slash, which JSONSerialization writes as `\/`.
    private static let escapeStops: UnsafePointer<UInt8> = stopTable([0x22, 0x5C, 0x2F])

    private static func stopTable(_ bytes: [UInt8]) -> UnsafePointer<UInt8> {
        let table = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
        table.initialize(repeating: 0, count: 256)
        for byte in bytes + Array(0..<0x20) { table[Int(byte)] = 1 }
        return UnsafePointer(table)
    }

    /// How many bytes from `start` (before `end`) are not in `stops`.
    private static func plainRun(_ base: UnsafePointer<UInt8>, from start: Int, to end: Int, stops: UnsafePointer<UInt8>) -> Int {
        var index = start
        while index < end, stops[Int(base[index])] == 0 { index += 1 }
        return index - start
    }

    private struct Reader {
        /// Valid UTF-8 without a zero byte, followed by one.
        let base: UnsafePointer<UInt8>
        let count: Int
        var index = 0
        static let maximumDepth = 512

        var current: UInt8? { index < count ? base[index] : nil }

        mutating func skipWhitespace() {
            while let byte = current, byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 {
                index += 1
            }
        }

        mutating func consume(_ literal: StaticString) -> Bool {
            let length = literal.utf8CodeUnitCount
            guard index + length <= count, memcmp(base + index, literal.utf8Start, length) == 0 else { return false }
            index += length
            return true
        }

        mutating func value(depth: Int) -> HookJSON? {
            switch current {
            case UInt8(ascii: "{"): return object(depth: depth + 1)
            case UInt8(ascii: "["): return array(depth: depth + 1)
            case UInt8(ascii: "\""):
                index += 1
                let start = index
                guard stringBody(decoding: false) != nil else { return nil }
                return .string(Array(UnsafeBufferPointer(start: base + start, count: index - 1 - start)))
            case UInt8(ascii: "t"): return consume("true") ? .bool(true) : nil
            case UInt8(ascii: "f"): return consume("false") ? .bool(false) : nil
            case UInt8(ascii: "n"): return consume("null") ? .null : nil
            case .some: return number()
            case nil: return nil
            }
        }

        mutating func object(depth: Int) -> HookJSON? {
            guard depth <= Self.maximumDepth else { return nil }
            index += 1
            var members: [(key: [UInt8], value: HookJSON)] = []
            var seenKeys: Set<[UInt8]> = []
            var hasNonASCIIKey = false
            skipWhitespace()
            if current == UInt8(ascii: "}") {
                index += 1
                return .object(members)
            }
            while true {
                guard current == UInt8(ascii: "\"") else { return nil }
                index += 1
                guard let key = stringBody(decoding: true) else { return nil }
                skipWhitespace()
                guard current == UInt8(ascii: ":") else { return nil }
                index += 1
                skipWhitespace()
                guard let value = value(depth: depth) else { return nil }
                // The first of two equal keys is kept. Keys are compared as
                // Unicode text, as JSONSerialization does ("e" plus an acute
                // accent equals "é").
                hasNonASCIIKey = hasNonASCIIKey || key.contains { $0 >= 0x80 }
                let isRepeated = hasNonASCIIKey
                    ? members.contains { String(decoding: $0.key, as: UTF8.self) == String(decoding: key, as: UTF8.self) }
                    : !seenKeys.insert(key).inserted
                if !isRepeated {
                    members.append((key, value))
                }
                skipWhitespace()
                if current == UInt8(ascii: ",") {
                    index += 1
                    skipWhitespace()
                    if current == UInt8(ascii: "}") {
                        index += 1
                        return .object(members)
                    }
                } else if current == UInt8(ascii: "}") {
                    index += 1
                    return .object(members)
                } else {
                    return nil
                }
            }
        }

        mutating func array(depth: Int) -> HookJSON? {
            guard depth <= Self.maximumDepth else { return nil }
            index += 1
            var elements: [HookJSON] = []
            skipWhitespace()
            if current == UInt8(ascii: "]") {
                index += 1
                return .array(elements)
            }
            while true {
                guard let element = value(depth: depth) else { return nil }
                elements.append(element)
                skipWhitespace()
                if current == UInt8(ascii: ",") {
                    index += 1
                    skipWhitespace()
                    if current == UInt8(ascii: "]") {
                        index += 1
                        return .array(elements)
                    }
                } else if current == UInt8(ascii: "]") {
                    index += 1
                    return .array(elements)
                } else {
                    return nil
                }
            }
        }

        /// Reads a string after its opening quote, through its closing
        /// quote. Refuses control characters, unknown escapes and unpaired
        /// surrogates. With `decoding`, returns its UTF-8 bytes (else none).
        mutating func stringBody(decoding: Bool) -> [UInt8]? {
            var decoded: [UInt8] = []
            while index < count {
                let run = HookJSON.plainRun(base, from: index, to: count, stops: HookJSON.stringStops)
                if decoding, run > 0 {
                    decoded.append(contentsOf: UnsafeBufferPointer(start: base + index, count: run))
                }
                index += run
                guard index < count else { return nil }
                let byte = base[index]
                index += 1
                if byte == UInt8(ascii: "\"") { return decoded }
                guard byte == UInt8(ascii: "\\"), index < count else { return nil }
                let escape = base[index]
                index += 1
                let unescaped: UInt8
                switch escape {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): unescaped = escape
                case UInt8(ascii: "b"): unescaped = 0x08
                case UInt8(ascii: "f"): unescaped = 0x0C
                case UInt8(ascii: "n"): unescaped = 0x0A
                case UInt8(ascii: "r"): unescaped = 0x0D
                case UInt8(ascii: "t"): unescaped = 0x09
                case UInt8(ascii: "u"):
                    guard var scalar = hexQuad() else { return nil }
                    if (0xD800...0xDBFF).contains(scalar) {
                        guard consume("\\u"), let low = hexQuad(), (0xDC00...0xDFFF).contains(low) else { return nil }
                        scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                    } else if (0xDC00...0xDFFF).contains(scalar) {
                        return nil
                    }
                    if decoding { decoded.append(contentsOf: UTF8.encode(Unicode.Scalar(scalar)!)!) }
                    continue
                default:
                    return nil
                }
                if decoding { decoded.append(unescaped) }
            }
            return nil
        }

        mutating func hexQuad() -> UInt32? {
            guard index + 4 <= count else { return nil }
            var value: UInt32 = 0
            for offset in 0..<4 {
                let byte = base[index + offset]
                let digit: UInt8
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
                case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
                case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
                default: return nil
                }
                value = value << 4 | UInt32(digit)
            }
            index += 4
            return value
        }

        /// `-? (0 | [1-9][0-9]*) (. [0-9]+)? ([eE] [+-]? [0-9]+)?`, finite.
        mutating func number() -> HookJSON? {
            let start = index
            func digits() -> Bool {
                let first = index
                while let byte = current, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) { index += 1 }
                return index > first
            }
            if current == UInt8(ascii: "-") { index += 1 }
            if current == UInt8(ascii: "0") {
                index += 1
                if let byte = current, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) { return nil }
            } else if !digits() {
                return nil
            }
            if current == UInt8(ascii: ".") {
                index += 1
                guard digits() else { return nil }
            }
            if current == UInt8(ascii: "e") || current == UInt8(ascii: "E") {
                index += 1
                if current == UInt8(ascii: "+") || current == UInt8(ascii: "-") { index += 1 }
                guard digits() else { return nil }
            }
            let text = Array(UnsafeBufferPointer(start: base + start, count: index - start))
            let value = (text + [0]).withUnsafeBufferPointer { buffer in
                strtod(UnsafeRawPointer(buffer.baseAddress!).assumingMemoryBound(to: CChar.self), nil)
            }
            return value.isFinite ? .number(text) : nil
        }
    }

    // MARK: Writing

    /// The compact JSON text.
    func serialized() -> [UInt8] {
        var output: [UInt8] = []
        write(into: &output)
        return output
    }

    private func write(into output: inout [UInt8]) {
        switch self {
        case .object(let members):
            output.append(UInt8(ascii: "{"))
            for (position, member) in members.enumerated() {
                if position > 0 { output.append(UInt8(ascii: ",")) }
                output.append(UInt8(ascii: "\""))
                Self.appendEscaped(member.key, to: &output)
                output.append(contentsOf: [UInt8(ascii: "\""), UInt8(ascii: ":")])
                member.value.write(into: &output)
            }
            output.append(UInt8(ascii: "}"))
        case .array(let elements):
            output.append(UInt8(ascii: "["))
            for (position, element) in elements.enumerated() {
                if position > 0 { output.append(UInt8(ascii: ",")) }
                element.write(into: &output)
            }
            output.append(UInt8(ascii: "]"))
        case .string(let text):
            output.append(UInt8(ascii: "\""))
            output.append(contentsOf: text)
            output.append(UInt8(ascii: "\""))
        case .number(let text):
            output.append(contentsOf: text)
        case .bool(let value):
            output.append(contentsOf: Array((value ? "true" : "false").utf8))
        case .null:
            output.append(contentsOf: Array("null".utf8))
        }
    }

    /// `bytes` escaped as JSONSerialization escapes a string.
    private static func appendEscaped(_ bytes: [UInt8], to output: inout [UInt8]) {
        let hex = Array("0123456789abcdef".utf8)
        bytes.withUnsafeBufferPointer { buffer in
            guard !buffer.isEmpty else { return }
            let base = buffer.baseAddress!
            var index = 0
            while index < bytes.count {
                let run = plainRun(base, from: index, to: bytes.count, stops: escapeStops)
                output.append(contentsOf: UnsafeBufferPointer(start: base + index, count: run))
                index += run
                guard index < bytes.count else { break }
                let byte = base[index]
                index += 1
                switch byte {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): output.append(contentsOf: [UInt8(ascii: "\\"), byte])
                case 0x08: output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "b")])
                case 0x0C: output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "f")])
                case 0x0A: output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "n")])
                case 0x0D: output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "r")])
                case 0x09: output.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "t")])
                default: output.append(contentsOf: Array("\\u00".utf8) + [hex[Int(byte >> 4)], hex[Int(byte & 0x0F)]])
                }
            }
        }
    }
}
