import Foundation

/// The exact text of each request's `id` in a line, so an answer can carry
/// it back unchanged (meetings-MCP design §10): `JSONDecoder` reads
/// 12345678901234567890 as a Double, and writing that back would change the
/// id the client waits for.
enum RawJSONIDs {
    /// For an object: its `id` token (nil without one). For an array: one
    /// entry per element. Anything else: nothing. `bytes` is valid JSON.
    static func scan(_ bytes: [UInt8]) -> [String?] {
        var scanner = Scanner(bytes: bytes)
        scanner.skipSpace()
        switch scanner.peek() {
        case UInt8(ascii: "{"):
            return [scanner.objectID()]
        case UInt8(ascii: "["):
            scanner.index += 1
            var ids: [String?] = []
            while true {
                scanner.skipSpace()
                switch scanner.peek() {
                case nil, UInt8(ascii: "]"):
                    return ids
                case UInt8(ascii: ","):
                    scanner.index += 1
                case UInt8(ascii: "{"):
                    ids.append(scanner.objectID())
                default:
                    ids.append(nil)
                    guard scanner.skipValue() else { return ids }
                }
            }
        default:
            return []
        }
    }

    /// Whether `token` is how `id` was written: a string for a string, a number for a number.
    static func token(_ token: String, writes id: JSONValue) -> Bool {
        guard let first = token.utf8.first else { return false }
        switch id {
        case .string: return first == UInt8(ascii: "\"")
        case .int, .double: return first == UInt8(ascii: "-") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first)
        default: return false
        }
    }

    static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private struct Scanner {
        let bytes: [UInt8]
        var index = 0

        func peek() -> UInt8? { index < bytes.count ? bytes[index] : nil }

        mutating func skipSpace() {
            while index < bytes.count, RawJSONIDs.isSpace(bytes[index]) { index += 1 }
        }

        /// Past one string (at its opening quote).
        mutating func skipString() -> Bool {
            guard peek() == UInt8(ascii: "\"") else { return false }
            index += 1
            while index < bytes.count {
                switch bytes[index] {
                case UInt8(ascii: "\\"):
                    index += 2
                case UInt8(ascii: "\""):
                    index += 1
                    return true
                default:
                    index += 1
                }
            }
            return false
        }

        /// Past one value of any kind.
        mutating func skipValue() -> Bool {
            switch peek() {
            case nil:
                return false
            case UInt8(ascii: "\""):
                return skipString()
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                var depth = 0
                while index < bytes.count {
                    switch bytes[index] {
                    case UInt8(ascii: "\""):
                        guard skipString() else { return false }
                        continue
                    case UInt8(ascii: "{"), UInt8(ascii: "["):
                        depth += 1
                    case UInt8(ascii: "}"), UInt8(ascii: "]"):
                        depth -= 1
                        if depth == 0 {
                            index += 1
                            return true
                        }
                    default:
                        break
                    }
                    index += 1
                }
                return false
            default:
                // A number, true, false or null.
                while index < bytes.count {
                    let byte = bytes[index]
                    if byte == UInt8(ascii: ",") || byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") || RawJSONIDs.isSpace(byte) {
                        break
                    }
                    index += 1
                }
                return true
            }
        }

        /// The `id` member's token of the object at `index` (the last one, as
        /// a decoder keeps), moving past the object.
        mutating func objectID() -> String? {
            guard peek() == UInt8(ascii: "{") else { return nil }
            index += 1
            var found: String?
            let idKey = Array("\"id\"".utf8)
            while true {
                skipSpace()
                switch peek() {
                case nil:
                    return found
                case UInt8(ascii: "}"):
                    index += 1
                    return found
                case UInt8(ascii: ","):
                    index += 1
                    continue
                default:
                    break
                }
                let keyStart = index
                guard skipString() else { return found }
                let isID = bytes[keyStart..<index].elementsEqual(idKey)
                skipSpace()
                guard peek() == UInt8(ascii: ":") else { return found }
                index += 1
                skipSpace()
                let valueStart = index
                guard skipValue() else { return found }
                if isID { found = String(decoding: bytes[valueStart..<index], as: UTF8.self) }
            }
        }
    }
}
