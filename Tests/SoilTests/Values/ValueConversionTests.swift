import Foundation
import Testing
import Soil

/// An enum which is both `Codable` and `RawRepresentable`, so the raw value is preferred
private enum Level: String, Codable, ValueConvertible {
    case low, high
}

@Suite("Value conversions")
struct ValueConversionTests {

    private let all: [Value] = [
        .null, .integer(1), .double(1.5), .string("a"), .data(Data([1])),
        .path(["a"]), .list([.integer(1)]), .map(["a": .integer(1)])
    ]

    @Test("Accessors only return matching types")
    func accessors() {
        #expect(all.compactMap(\.integerValue) == [1])
        #expect(all.compactMap(\.doubleValue) == [1.5])
        #expect(all.compactMap(\.stringValue) == ["a"])
        #expect(all.compactMap(\.dataValue) == [Data([1])])
        #expect(all.compactMap(\.pathValue) == [["a"]])
        #expect(all.compactMap(\.listValue) == [[.integer(1)]])
        #expect(all.compactMap(\.mapValue) == [["a": .integer(1)]])
    }

    @Test("Descriptions")
    func descriptions() {
        // Doubles are formatted using the current locale, so they are excluded
        let descriptions = all.filter { $0.doubleValue == nil }.map(\.description)
        #expect(descriptions == ["null", "1", "'a'", "01 (Data)", "/a", "1", "a = 1"])
    }

    @Test("Integer types")
    func integers() throws {
        #expect(try Int16(-3).soilValue == .integer(-3))
        #expect(try Int32(-3).soilValue == .integer(-3))
        #expect(try UInt(3).soilValue == .integer(3))
        #expect(try UInt32(3).soilValue == .integer(3))
        #expect(Int16(soilValue: .integer(-3)) == -3)
        #expect(Int32(soilValue: .double(-3)) == -3)
        #expect(UInt(soilValue: .integer(3)) == 3)
        #expect(UInt32(soilValue: .integer(3)) == 3)
        // Out of range, fractional or other types
        #expect(UInt(soilValue: .integer(-1)) == nil)
        #expect(Int16(soilValue: .double(1.5)) == nil)
        #expect(Int32(soilValue: .string("1")) == nil)
        #expect(throws: EncodingError.self) {
            try UInt(UInt.max).soilValue
        }
    }

    @Test("Raw representable and codable types use the raw value")
    func rawRepresentableCodable() throws {
        #expect(try Level.high.soilValue == .string("high"))
        #expect(Level(soilValue: .string("low")) == .low)
        #expect(Level(soilValue: .string("medium")) == nil)
        #expect(Level(soilValue: .integer(1)) == nil)
    }

    @Test("Foundation types")
    func foundation() throws {
        let url = try #require(URL(string: "https://example.com/a?b=c"))
        #expect(url.soilValue == .string("https://example.com/a?b=c"))
        #expect(URL(soilValue: .string("https://example.com/a?b=c")) == url)
        #expect(URL(soilValue: .integer(1)) == nil)

        #expect(UUID(soilValue: .integer(1)) == nil)
        #expect(UUID(soilValue: .string("invalid")) == nil)
        #expect(Data(soilValue: .string("a")) == nil)
        #expect(Path(soilValue: .list([.string("a")])) == nil)
        #expect(Date(soilValue: .string("now")) == nil)
        #expect(Date(soilValue: .double(.infinity)) == nil)
        #expect(Date(soilValue: .integer(10)) == Date(timeIntervalSince1970: 10))
    }

    @Test("Containers with invalid elements")
    func invalidContainers() {
        #expect([Int](soilValue: .list([.integer(1), .string("a")])) == nil)
        #expect([Int](soilValue: .map([:])) == nil)
        #expect(Set<Int>(soilValue: .list([.string("a")])) == nil)
        #expect([String: Int](soilValue: .map(["a": .string("a")])) == nil)
        #expect([String: Int](soilValue: .list([])) == nil)
        #expect(Int?(soilValue: .string("a")) == nil)
    }
}
