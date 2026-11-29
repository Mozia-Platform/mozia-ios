import Foundation

/// A JSON value: the one model the SDK uses for every dynamic payload it sends or receives.
///
/// Request bodies are encoded from `JSONValue` with `JSONEncoder`, never with
/// `JSONSerialization`. `JSONSerialization` raises an Objective-C exception for a value it
/// cannot write (an `AnyCodable`, a `Date`, a custom struct), and Swift cannot catch that:
/// the app terminates. Converting through ``JSONValue/init(validating:)`` instead turns
/// every such value into a thrown ``MoziaError`` with code `INVALID_JSON_VALUE`.
public enum JSONValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// The value as plain Foundation types: `NSNull`, `Bool`, `Int`, `Double`, `String`,
    /// `[Any]` or `[String: Any]`. Every one of them is accepted back by the SDK's writes.
    public var anyValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map(\.anyValue)
        case .object(let o): return o.mapValues(\.anyValue)
        }
    }

    /// Converts a dynamic value, or throws `MoziaError` code `INVALID_JSON_VALUE` (status 0,
    /// no request sent) naming the first value JSON cannot carry and where it is.
    ///
    /// Accepted: `nil`/`NSNull`, `Bool`, every integer type that fits `Int`, finite
    /// `Float`/`Double`/`Decimal`, `String`/`Substring`, `NSNumber`, arrays, dictionaries with
    /// `String` keys, `AnyCodable` and `JSONValue` (so a record's `data` can be written back
    /// as it was read). Everything else — `Date`, `Data`, `URL`, sets, custom types — is
    /// refused rather than guessed at: convert it to a string or number first.
    public init(validating value: Any) throws {
        self = try JSONValue.convert(value, path: "$")
    }

    static func convert(_ value: Any, path: String) throws -> JSONValue {
        // An Optional boxed in Any: unwrap it, or treat a nil as JSON null.
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let wrapped = mirror.children.first?.value else { return .null }
            return try convert(wrapped, path: path)
        }

        switch value {
        case let v as JSONValue: return v
        case let v as AnyCodable: return try v.validatedJSON(path: path)
        case is NSNull: return .null
        default: break
        }

        // Exact Swift types first. On Apple platforms a boxed Int also casts to Bool and to
        // NSNumber, so `as?` alone cannot tell `1` from `true`.
        let type = type(of: value)
        if type == Bool.self, let b = value as? Bool { return .bool(b) }
        if type == String.self, let s = value as? String { return .string(s) }
        if type == Substring.self, let s = value as? Substring { return .string(String(s)) }
        if type == Int.self, let i = value as? Int { return .int(i) }
        if let i = try integer(value, type: type, path: path) { return .int(i) }
        if type == Double.self, let d = value as? Double { return try finite(d, path: path) }
        if type == Float.self, let f = value as? Float { return try finite(Double(f), path: path) }
        if type == Decimal.self, let d = value as? Decimal {
            return try finite(NSDecimalNumber(decimal: d).doubleValue, path: path)
        }
        if let n = value as? NSNumber, type != Date.self {
            return try number(n, path: path)
        }
        if let s = value as? String { return .string(s) } // NSString and other bridged strings

        if let dict = value as? [String: Any] {
            var out: [String: JSONValue] = [:]
            for (key, element) in dict {
                out[key] = try convert(element, path: "\(path).\(key)")
            }
            return .object(out)
        }
        if let dict = value as? [AnyHashable: Any] {
            var out: [String: JSONValue] = [:]
            for (key, element) in dict {
                guard let k = key.base as? String else {
                    throw invalid("a dictionary key of type \(Swift.type(of: key.base))", path: path)
                }
                out[k] = try convert(element, path: "\(path).\(k)")
            }
            return .object(out)
        }
        if let array = value as? [Any] {
            return .array(try array.enumerated().map { try convert($0.element, path: "\(path)[\($0.offset)]") })
        }

        throw invalid("a value of type \(type)", path: path)
    }

    private static func integer(_ value: Any, type: Any.Type, path: String) throws -> Int? {
        switch value {
        case let v as Int8 where type == Int8.self: return Int(v)
        case let v as Int16 where type == Int16.self: return Int(v)
        case let v as Int32 where type == Int32.self: return Int(v)
        case let v as Int64 where type == Int64.self: return try fits(v, path: path)
        case let v as UInt where type == UInt.self: return try fits(v, path: path)
        case let v as UInt8 where type == UInt8.self: return Int(v)
        case let v as UInt16 where type == UInt16.self: return Int(v)
        case let v as UInt32 where type == UInt32.self: return try fits(v, path: path)
        case let v as UInt64 where type == UInt64.self: return try fits(v, path: path)
        default: return nil
        }
    }

    private static func fits<T: BinaryInteger>(_ v: T, path: String) throws -> Int {
        guard let i = Int(exactly: v) else { throw invalid("the integer \(v), which does not fit Int", path: path) }
        return i
    }

    private static func finite(_ d: Double, path: String) throws -> JSONValue {
        guard d.isFinite else { throw invalid("the non-finite number \(d)", path: path) }
        return .double(d)
    }

    private static func number(_ n: NSNumber, path: String) throws -> JSONValue {
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
        switch String(cString: n.objCType) {
        case "f", "d": return try finite(n.doubleValue, path: path)
        case "Q", "L", "I", "S", "C": return .int(try fits(n.uint64Value, path: path))
        default:
            if n is NSDecimalNumber { return try finite(n.doubleValue, path: path) }
            return .int(try fits(n.int64Value, path: path))
        }
    }

    static func invalid(_ what: String, path: String) -> MoziaError {
        MoziaError(
            message: "Cannot send \(what) at \(path) as JSON. Convert it to a string, number, bool, array or dictionary first.",
            status: 0,
            code: MoziaError.Code.invalidJSONValue
        )
    }

    /// JSON text for a request body or query parameter: compact, sorted keys, `/` unescaped.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    func encodedString() throws -> String {
        String(decoding: try encoded(), as: UTF8.self)
    }

    /// Member access for objects; nil for every other case.
    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var intValue: Int? { if case .int(let i) = self { return i }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not a JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral,
    ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

/// Type-erased Codable for dynamic JSON, kept for source compatibility.
///
/// It now stores a ``JSONValue``, which makes it `Sendable` and lets a decoded record's
/// `data` be passed straight back into `records.create`/`update`/`patch`. `value` still
/// returns plain Foundation types. A value that JSON cannot carry (wrapped with the
/// non-throwing `init(_:)`) is kept as an error marker: `value` is `NSNull`, and encoding
/// it — or writing it in a record — throws instead of silently sending `null`.
public struct AnyCodable: Codable, Sendable, Hashable {
    public let jsonValue: JSONValue
    private let invalidReason: String?

    /// The value as Foundation types (`NSNull`, `Bool`, `Int`, `Double`, `String`, `[Any]`,
    /// `[String: Any]`).
    public var value: Any { jsonValue.anyValue }

    public init(_ value: Any) {
        do {
            jsonValue = try JSONValue.convert(value, path: "$")
            invalidReason = nil
        } catch {
            jsonValue = .null
            invalidReason = (error as? MoziaError)?.message ?? "\(error)"
        }
    }

    public init(_ json: JSONValue) {
        jsonValue = json
        invalidReason = nil
    }

    /// Like `init(_:)`, but throws `INVALID_JSON_VALUE` instead of storing an error marker.
    public init(validating value: Any) throws {
        jsonValue = try JSONValue(validating: value)
        invalidReason = nil
    }

    func validatedJSON(path: String) throws -> JSONValue {
        if invalidReason != nil {
            // Re-run the conversion error with the caller's path for a useful message.
            throw MoziaError(
                message: "Cannot send an AnyCodable at \(path) as JSON: \(invalidReason!)",
                status: 0,
                code: MoziaError.Code.invalidJSONValue
            )
        }
        return jsonValue
    }

    public init(from decoder: Decoder) throws {
        jsonValue = try JSONValue(from: decoder)
        invalidReason = nil
    }

    public func encode(to encoder: Encoder) throws {
        if let reason = invalidReason {
            throw EncodingError.invalidValue(
                self,
                EncodingError.Context(codingPath: encoder.codingPath, debugDescription: reason)
            )
        }
        try jsonValue.encode(to: encoder)
    }
}

/// Converts a `[String: Any]` payload argument, throwing `INVALID_JSON_VALUE` for a value
/// JSON cannot carry.
func jsonObject(_ dict: [String: Any], path: String) throws -> JSONValue {
    var out: [String: JSONValue] = [:]
    for (key, value) in dict {
        out[key] = try JSONValue.convert(value, path: "\(path).\(key)")
    }
    return .object(out)
}

extension KeyedDecodingContainer {
    /// A record's top-level `data` or `acl` as an object, whatever JSON shape it came in.
    ///
    /// PHP encodes an array whose keys are exactly `0..n-1` as a JSON list, so Core sends `[]`
    /// for a record whose fields are all hidden from the caller and `["a","b"]` for one whose
    /// keys are `"0"` and `"1"`. Decoding the list as a dictionary under `try?` turned a
    /// non-empty list into `[:]` without a word, losing the values. Now:
    ///
    /// - an object: unchanged (numeric-string keys stay strings);
    /// - a list: keyed by index (`["a","b"]` -> `["0": "a", "1": "b"]`), values unchanged;
    /// - absent or `null`: nil, so the caller can tell "not sent" apart;
    /// - any other value (Core never sends one): an empty object.
    ///
    /// Only the top level: values inside `data` are user content, and a nested `[]` may have
    /// been stored as `{}`, so they are passed through untouched.
    func decodeRecordObject(forKey key: Key) throws -> [String: AnyCodable]? {
        guard let value = try decodeIfPresent(JSONValue.self, forKey: key) else { return nil }
        switch value {
        case .object(let object):
            return object.mapValues { AnyCodable($0) }
        case .array(let list):
            var object: [String: AnyCodable] = [:]
            for (index, element) in list.enumerated() {
                object[String(index)] = AnyCodable(element)
            }
            return object
        default:
            return [:]
        }
    }
}
