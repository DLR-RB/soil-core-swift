import Foundation
import Testing
import Soil

/// A coding key accepting any string or integer, to test the containers with arbitrary keys
private struct AnyKey: CodingKey {

    let stringValue: String

    let intValue: Int?

    init(_ string: String) {
        self.stringValue = string
        self.intValue = nil
    }

    init?(stringValue: String) {
        self.init(stringValue)
    }

    init?(intValue: Int) {
        self.stringValue = "\(intValue)"
        self.intValue = intValue
    }
}

/// A type with a property for each primitive type, encoded with the synthesized keyed containers
private struct KeyedPrimitives: Codable, Equatable {
    var bool = true
    var string = "text"
    var double = 1.5
    var float: Float = 2.5
    var int = -1
    var int8: Int8 = -8
    var int16: Int16 = -16
    var int32: Int32 = -32
    var int64: Int64 = -64
    var uint: UInt = 1
    var uint8: UInt8 = 8
    var uint16: UInt16 = 16
    var uint32: UInt32 = 32
    var uint64: UInt64 = 64
    var missing: Int? = nil
    var present: Int? = 3
    var date = Date(timeIntervalSince1970: 100)

    static let encoded: Value = .map([
        "bool": .integer(1),
        "string": .string("text"),
        "double": .double(1.5),
        "float": .double(2.5),
        "int": .integer(-1),
        "int8": .integer(-8),
        "int16": .integer(-16),
        "int32": .integer(-32),
        "int64": .integer(-64),
        "uint": .integer(1),
        "uint8": .integer(8),
        "uint16": .integer(16),
        "uint32": .integer(32),
        "uint64": .integer(64),
        "present": .integer(3),
        "date": .double(100),
    ])
}

/// A type encoding all primitives manually into an unkeyed container
private struct UnkeyedPrimitives: Codable, Equatable {
    var bool = false
    var string = "text"
    var double = 1.5
    var float: Float = 2.5
    var int = -1
    var int8: Int8 = -8
    var int16: Int16 = -16
    var int32: Int32 = -32
    var int64: Int64 = -64
    var uint: UInt = 1
    var uint8: UInt8 = 8
    var uint16: UInt16 = 16
    var uint32: UInt32 = 32
    var uint64: UInt64 = 64
    var optional: Int? = nil
    var date = Date(timeIntervalSince1970: 100)

    static let encoded: Value = .list([
        .integer(0), .string("text"), .double(1.5), .double(2.5),
        .integer(-1), .integer(-8), .integer(-16), .integer(-32), .integer(-64),
        .integer(1), .integer(8), .integer(16), .integer(32), .integer(64),
        .null, .double(100)
    ])

    init() { }

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        #expect(container.currentIndex == 0)
        bool = try container.decode(Bool.self)
        string = try container.decode(String.self)
        double = try container.decode(Double.self)
        float = try container.decode(Float.self)
        int = try container.decode(Int.self)
        int8 = try container.decode(Int8.self)
        int16 = try container.decode(Int16.self)
        int32 = try container.decode(Int32.self)
        int64 = try container.decode(Int64.self)
        uint = try container.decode(UInt.self)
        uint8 = try container.decode(UInt8.self)
        uint16 = try container.decode(UInt16.self)
        uint32 = try container.decode(UInt32.self)
        uint64 = try container.decode(UInt64.self)
        optional = try container.decodeNil() ? nil : try container.decode(Int.self)
        // A non-null value is not consumed by `decodeNil()`
        #expect(try !container.decodeNil())
        date = try container.decode(Date.self)
        #expect(container.isAtEnd)
        #expect(try !container.decodeNil())
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(bool)
        try container.encode(string)
        try container.encode(double)
        try container.encode(float)
        try container.encode(int)
        try container.encode(int8)
        try container.encode(int16)
        try container.encode(int32)
        try container.encode(int64)
        try container.encode(uint)
        try container.encode(uint8)
        try container.encode(uint16)
        try container.encode(uint32)
        try container.encode(uint64)
        if let optional {
            try container.encode(optional)
        } else {
            try container.encodeNil()
        }
        try container.encode(date)
        #expect(container.count == 16)
    }
}

/// A type using nested and super containers within a keyed container
private struct KeyedNesting: Codable, Equatable {
    var nested = ["a": 1]
    var list = [1, 2]
    var parent = "parent"
    var custom = "custom"
    var null = true

    static let encoded: Value = .map([
        "nested": .map(["a": .integer(1)]),
        "list": .list([.integer(1), .integer(2)]),
        "super": .string("parent"),
        "custom": .string("custom"),
        "null": .null,
    ])

    init() { }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        #expect(Set(container.allKeys.map(\.stringValue)) == ["nested", "list", "super", "custom", "null"])
        #expect(container.contains(AnyKey("nested")))
        #expect(!container.contains(AnyKey("other")))
        let nestedContainer = try container.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("nested"))
        nested = ["a": try nestedContainer.decode(Int.self, forKey: AnyKey("a"))]
        var listContainer = try container.nestedUnkeyedContainer(forKey: AnyKey("list"))
        list = [try listContainer.decode(Int.self), try listContainer.decode(Int.self)]
        parent = try String(from: container.superDecoder())
        custom = try String(from: container.superDecoder(forKey: AnyKey("custom")))
        // Missing keys are treated as `nil`
        null = try container.decodeNil(forKey: AnyKey("null")) && container.decodeNil(forKey: AnyKey("other"))
        // A super decoder for a missing key decodes `nil`
        #expect(try Int?(from: container.superDecoder(forKey: AnyKey("other"))) == nil)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: AnyKey.self)
        var nestedContainer = container.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("nested"))
        for (key, value) in nested {
            try nestedContainer.encode(value, forKey: AnyKey(key))
        }
        var listContainer = container.nestedUnkeyedContainer(forKey: AnyKey("list"))
        for value in list {
            try listContainer.encode(value)
        }
        try parent.encode(to: container.superEncoder())
        try custom.encode(to: container.superEncoder(forKey: AnyKey("custom")))
        if null {
            try container.encodeNil(forKey: AnyKey("null"))
        }
    }
}

/// A type using nested and super containers within an unkeyed container
private struct UnkeyedNesting: Codable, Equatable {
    var nested = ["a": 1]
    var list = [1, 2]
    var parent = "parent"

    static let encoded: Value = .list([
        .map(["a": .integer(1)]),
        .list([.integer(1), .integer(2)]),
        .string("parent"),
    ])

    init() { }

    init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        let nestedContainer = try container.nestedContainer(keyedBy: AnyKey.self)
        nested = ["a": try nestedContainer.decode(Int.self, forKey: AnyKey("a"))]
        var listContainer = try container.nestedUnkeyedContainer()
        list = [try listContainer.decode(Int.self), try listContainer.decode(Int.self)]
        parent = try String(from: container.superDecoder())
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        var nestedContainer = container.nestedContainer(keyedBy: AnyKey.self)
        for (key, value) in nested {
            try nestedContainer.encode(value, forKey: AnyKey(key))
        }
        var listContainer = container.nestedUnkeyedContainer()
        for value in list {
            try listContainer.encode(value)
        }
        try parent.encode(to: container.superEncoder())
    }
}

/// A type that encodes a nested `Encodable` in a single value container
private struct Wrapper: Codable, Equatable {
    var inner: KeyedPrimitives

    init(inner: KeyedPrimitives) {
        self.inner = inner
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        #expect(!container.decodeNil())
        inner = try container.decode(KeyedPrimitives.self)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(inner)
    }
}

private let userInfoKey = CodingUserInfoKey(rawValue: "test")!

/// A type which encodes the user info value instead of its own content
private struct UserInfoReader: Codable {

    var info: String?

    init(info: String?) {
        self.info = info
    }

    init(from decoder: any Decoder) throws {
        info = decoder.userInfo[userInfoKey] as? String
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(encoder.userInfo[userInfoKey] as? String ?? "none")
    }
}

/// A type that encodes an integer which can't be represented by SOIL
struct UnrepresentableInteger: Encodable {

    enum Container {
        case keyed, unkeyed, single
    }

    let container: Container

    func encode(to encoder: any Encoder) throws {
        switch container {
        case .keyed:
            var container = encoder.container(keyedBy: AnyKey.self)
            try container.encode(UInt64.max, forKey: AnyKey("value"))
        case .unkeyed:
            var container = encoder.unkeyedContainer()
            try container.encode(UInt64.max)
        case .single:
            var container = encoder.singleValueContainer()
            try container.encode(UInt64.max)
        }
    }
}

@Suite("Value encoder and decoder")
struct ValueCodingTests {

    private func roundTrip<T: Codable & Equatable>(_ value: T, expected: Value) throws {
        let encoded = try ValueEncoder().encode(value)
        #expect(encoded == expected)
        let decoded = try ValueDecoder().decode(T.self, from: encoded)
        #expect(decoded == value)
    }

    @Test("Primitives in single value containers")
    func singleValuePrimitives() throws {
        try roundTrip(true, expected: .integer(1))
        try roundTrip("text", expected: .string("text"))
        try roundTrip(1.5, expected: .double(1.5))
        try roundTrip(Float(2.5), expected: .double(2.5))
        try roundTrip(-1, expected: .integer(-1))
        try roundTrip(Int8(-8), expected: .integer(-8))
        try roundTrip(Int16(-16), expected: .integer(-16))
        try roundTrip(Int32(-32), expected: .integer(-32))
        try roundTrip(Int64(-64), expected: .integer(-64))
        try roundTrip(UInt(1), expected: .integer(1))
        try roundTrip(UInt8(8), expected: .integer(8))
        try roundTrip(UInt16(16), expected: .integer(16))
        try roundTrip(UInt32(32), expected: .integer(32))
        try roundTrip(UInt64(64), expected: .integer(64))
        try roundTrip(Int?.none, expected: .null)
    }

    @Test("Primitives in keyed containers")
    func keyedPrimitives() throws {
        try roundTrip(KeyedPrimitives(), expected: KeyedPrimitives.encoded)
    }

    @Test("Primitives in unkeyed containers")
    func unkeyedPrimitives() throws {
        try roundTrip(UnkeyedPrimitives(), expected: UnkeyedPrimitives.encoded)
    }

    @Test("Nested containers in keyed containers")
    func keyedNesting() throws {
        try roundTrip(KeyedNesting(), expected: KeyedNesting.encoded)
    }

    @Test("Nested containers in unkeyed containers")
    func unkeyedNesting() throws {
        try roundTrip(UnkeyedNesting(), expected: UnkeyedNesting.encoded)
    }

    @Test("Encodable values in single value containers")
    func singleValueEncodable() throws {
        try roundTrip(Wrapper(inner: KeyedPrimitives()), expected: KeyedPrimitives.encoded)
    }

    @Test("Collections of codable types")
    func collections() throws {
        try roundTrip([KeyedPrimitives(), KeyedPrimitives()], expected: .list([KeyedPrimitives.encoded, KeyedPrimitives.encoded]))
        try roundTrip(["a": UnkeyedPrimitives()], expected: .map(["a": UnkeyedPrimitives.encoded]))
    }

    @Test("User info is passed to the containers")
    func userInfo() throws {
        var encoder = ValueEncoder()
        #expect(try encoder.encode(UserInfoReader(info: nil)) == .string("none"))
        encoder.userInfo[userInfoKey] = "info"
        #expect(try encoder.encode(UserInfoReader(info: nil)) == .string("info"))
        // The user info is also available in nested containers
        #expect(try encoder.encode([UserInfoReader(info: nil)]) == .list([.string("info")]))

        var decoder = ValueDecoder()
        #expect(try decoder.decode(UserInfoReader.self, from: .null).info == nil)
        decoder.userInfo[userInfoKey] = "info"
        #expect(try decoder.decode(UserInfoReader.self, from: .null).info == "info")
        #expect(try decoder.decode([String: UserInfoReader].self, from: .map(["a": .null]))["a"]?.info == "info")
    }

    @Test("Integers too large for SOIL values throw", arguments: [UnrepresentableInteger.Container.keyed, .unkeyed, .single])
    func largeIntegers(container: UnrepresentableInteger.Container) throws {
        #expect(throws: EncodingError.self) {
            try ValueEncoder().encode(UnrepresentableInteger(container: container))
        }
    }

    @Test("Type mismatches throw")
    func typeMismatch() throws {
        let decoder = ValueDecoder()
        // Keyed container from a non-map
        #expect(throws: DecodingError.self) {
            try decoder.decode(KeyedPrimitives.self, from: .list([]))
        }
        // Unkeyed container from a non-list
        #expect(throws: DecodingError.self) {
            try decoder.decode(UnkeyedPrimitives.self, from: .map([:]))
        }
        // Direct value convertible types
        #expect(throws: DecodingError.self) {
            try decoder.decode(Date.self, from: .string("now"))
        }
        // Primitives
        #expect(throws: DecodingError.self) {
            try decoder.decode(Int.self, from: .string("1"))
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode(UInt8.self, from: .integer(256))
        }
    }

    @Test("Errors contain the coding path")
    func errorCodingPath() throws {
        let decoder = ValueDecoder()

        // Wrong type in a nested list
        do {
            _ = try decoder.decode([String: [Int]].self, from: .map(["a": .list([.integer(1), .string("b")])]))
            Issue.record("Expected an error")
        } catch DecodingError.typeMismatch(_, let context) {
            #expect(context.codingPath.map(\.stringValue) == ["a", "1"])
        }

        // Missing key
        var invalid = KeyedPrimitives.encoded.mapValue!
        invalid["int"] = nil
        do {
            _ = try decoder.decode(KeyedPrimitives.self, from: .map(invalid))
            Issue.record("Expected an error")
        } catch DecodingError.keyNotFound(let key, _) {
            #expect(key.stringValue == "int")
        }

        // Unkeyed container at end
        var short = UnkeyedPrimitives.encoded.listValue!
        short.removeLast(2)
        do {
            _ = try decoder.decode(UnkeyedPrimitives.self, from: .list(short))
            Issue.record("Expected an error")
        } catch DecodingError.valueNotFound(_, let context) {
            #expect(context.codingPath.map(\.stringValue) == ["14"])
            #expect(context.codingPath.first?.intValue == 14)
        }
    }
}
