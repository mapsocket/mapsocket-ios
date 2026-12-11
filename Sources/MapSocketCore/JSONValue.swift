import Foundation

/// Any JSON value. Used for `metadata` and for the parts of API responses that are free-form (geometry, chains…).
///
/// Build one with literals (`["plan": "gold", "visits": 3]`) or from Foundation values with ``init(any:)``.
public enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let n): try container.encode(n)
        case .bool(let b): try container.encode(b)
        case .object(let o): try container.encode(o)
        case .array(let a): try container.encode(a)
        case .null: try container.encodeNil()
        }
    }

    /// Converts Foundation values (`String`, numbers, `Bool`, `NSNull`, arrays, `[String: Any]`) — what React Native
    /// and Flutter bridges hand over. Returns nil for anything else.
    public init?(any value: Any?) {
        guard let value = value else {
            self = .null
            return
        }
        if let v = value as? JSONValue {
            self = v
            return
        }
        if value is NSNull {
            self = .null
            return
        }
        if let s = value as? String {
            self = .string(s)
            return
        }
        // Native Swift Bool before numbers: on Apple platforms `1 as? Bool` succeeds through NSNumber bridging.
        if type(of: value) == Bool.self, let b = value as? Bool {
            self = .bool(b)
            return
        }
        #if canImport(Darwin)
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else {
                self = .number(n.doubleValue)
            }
            return
        }
        #endif
        if let i = value as? Int {
            self = .number(Double(i))
            return
        }
        if let d = value as? Double {
            self = .number(d)
            return
        }
        if let f = value as? Float {
            self = .number(Double(f))
            return
        }
        if let i = value as? Int64 {
            self = .number(Double(i))
            return
        }
        if let b = value as? Bool {
            self = .bool(b)
            return
        }
        if let dict = value as? [String: Any] {
            var out: [String: JSONValue] = [:]
            for (k, v) in dict {
                guard let j = JSONValue(any: v) else { return nil }
                out[k] = j
            }
            self = .object(out)
            return
        }
        if let arr = value as? [Any] {
            var out: [JSONValue] = []
            for v in arr {
                guard let j = JSONValue(any: v) else { return nil }
                out.append(j)
            }
            self = .array(out)
            return
        }
        return nil
    }

    /// The value as Foundation types (`NSNull` for null), for bridges.
    public var anyValue: Any {
        switch self {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b
        case .object(let o): return o.mapValues { $0.anyValue }
        case .array(let a): return a.map { $0.anyValue }
        case .null: return NSNull()
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var doubleValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }
}

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
}

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .number(value) }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        var o: [String: JSONValue] = [:]
        for (k, v) in elements {
            o[k] = v
        }
        self = .object(o)
    }
}
