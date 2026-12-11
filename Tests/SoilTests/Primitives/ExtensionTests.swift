import Foundation
import Testing
@testable import Soil

@Suite("Extensions")
struct ExtensionTests {

    @Test("Insert into sorted array")
    func insertIntoSorted() throws {
        var start = [1, 2, 4, 5]
        start.insertIntoSorted(3)
        #expect(start == [1, 2, 3, 4, 5])
        start.insertIntoSorted(0)
        start.insertIntoSorted(6)
        #expect(start == [0, 1, 2, 3, 4, 5, 6])
    }

    @Test("Insert into sorted array with comparator")
    func insertIntoSortedWithComparator() throws {
        // Sorted in decreasing order
        var start = [5, 4, 2, 1]
        start.insertIntoSorted(3, where: >)
        #expect(start == [5, 4, 3, 2, 1])
        start.insertIntoSorted(6, where: >)
        start.insertIntoSorted(0, where: >)
        #expect(start == [6, 5, 4, 3, 2, 1, 0])
    }

    @Test("Comparing optionals, with nil as infinity")
    func optionalComparison() {
        let one: Int? = 1
        let two: Int? = 2
        let infinity: Int? = nil

        #expect(one < two)
        #expect(!(two < one))
        #expect(one < infinity)
        #expect(!(infinity < one))
        #expect(!(infinity < infinity))

        #expect(two >= one)
        #expect(one >= one)
        #expect(!(one >= two))
        #expect(infinity >= one)
        #expect(infinity >= infinity)
        #expect(!(one >= infinity))

        #expect(two > one)
        #expect(!(one > one))
        #expect(infinity > one)
        #expect(!(one > infinity))
        #expect(!(infinity > infinity))
    }

    @Test("Integer changes")
    func integerChanges() {
        let value: Int? = 3
        #expect(value?.adding(2) == 5)
        #expect(value?.subtracting(2) == 1)
    }

    @Test("Random integers")
    func randomIntegers() {
        // Extremely unlikely to produce the same value repeatedly
        let values = Set((0..<10).map { _ in Int.random() })
        #expect(values.count > 1)
    }

    @Test("Hex encoding of data")
    func hex() {
        #expect(Data([0x00, 0xAB, 0x10]).hex.lowercased() == "00ab10")
    }
}
