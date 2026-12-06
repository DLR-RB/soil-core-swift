import Foundation
import Testing
import Soil

@Suite("Path Rules")
struct PathRulesTests {

    /// A tree with the structure `/a=1`, `/b=2`, `/b/c=3`, `/d=4`
    private let tree = ImmutableSampleTree(children: [
        "a": ImmutableSampleTree(value: .integer(1)),
        "b": ImmutableSampleTree(value: .integer(2), children: [
            "c": ImmutableSampleTree(value: .integer(3))
        ]),
        "d": ImmutableSampleTree(value: .integer(4)),
    ])

    @Test("Rules are values")
    func valueSemantics() {
        var rules = PathRules()
        rules.include(["a"], depth: nil)
        var copy = rules
        copy.exclude(["a"], depth: nil)

        #expect(rules.isIncluded(["a"]))
        #expect(!copy.isIncluded(["a"]))
    }

    @Test("Full inclusion of a region")
    func includesAll() {
        var rules = PathRules()
        rules.include(["a"], depth: nil)
        rules.exclude(["a", "x"], depth: nil)

        #expect(rules.includesAll(at: ["a", "b"], depth: nil))
        #expect(!rules.includesAll(at: ["a"], depth: nil))
        #expect(!rules.includesAll(at: ["a", "x"], depth: 0))
        #expect(!rules.includesAll(at: [], depth: 0))

        var limited = PathRules()
        limited.include(["a"], depth: 1)
        #expect(limited.includesAll(at: ["a"], depth: 1))
        #expect(!limited.includesAll(at: ["a"], depth: 2))
        #expect(!limited.includesAll(at: ["a"], depth: nil))
    }

    @Test("Partial inclusion of a region")
    func includesAny() {
        var rules = PathRules()
        rules.include(["a", "b"], depth: 0)

        #expect(rules.includesAny(at: [], depth: nil))
        #expect(rules.includesAny(at: ["a"], depth: 1))
        #expect(!rules.includesAny(at: ["a"], depth: 0))
        #expect(!rules.includesAny(at: ["c"], depth: nil))
        #expect(!PathRules().includesAny(at: [], depth: nil))
    }

    @Test("Reduction keeps the structure leading to included nodes")
    func reduceStructure() throws {
        var rules = PathRules()
        rules.include(["a"], depth: nil)
        rules.include(["b", "c"], depth: nil)

        var didRemove = false
        let reduced = try #require(rules.reduce(tree, keepingEmptyNodes: false, didRemove: &didRemove))

        #expect(didRemove)
        #expect(Set(reduced.children.keys) == ["a", "b"])
        #expect(reduced.children["b"]?.samples.isEmpty == true)
        #expect(reduced.children["b"]?.children["c"]?.currentValue == .integer(3))
    }

    @Test("Reduction without removals")
    func reduceUnchanged() {
        var rules = PathRules()
        rules.include([], depth: nil)

        var didRemove = false
        let reduced = rules.reduce(tree, keepingEmptyNodes: false, didRemove: &didRemove)

        #expect(reduced?.totalNumberOfSamples == 4)
        #expect(!didRemove)
    }

    @Test("Reduction of trees without samples")
    func reduceEmptyNodes() throws {
        let structure = ImmutableSampleTree(children: [
            "a": ImmutableSampleTree(),
            "b": ImmutableSampleTree(),
        ])
        var rules = PathRules()
        rules.include(["a"], depth: nil)

        #expect(rules.reduce(structure) == nil)

        let reduced = try #require(rules.reduce(structure, keepingEmptyNodes: true))
        #expect(Set(reduced.children.keys) == ["a"])
    }

    @Test("Reduction at a path")
    func reduceAtPath() {
        var rules = PathRules()
        rules.include(["x", "a"], depth: nil)

        let reduced = rules.reduce(tree, at: ["x"])

        #expect(reduced.map { Set($0.children.keys) } == ["a"])
    }

    @Test("Included nodes of a tree")
    func includedNodes() {
        var rules = PathRules()
        rules.include([], depth: nil)
        rules.exclude(["b"], depth: 0)

        let nodes = Set(rules.includedNodes(in: tree))

        #expect(nodes == [[], ["a"], ["b", "c"], ["d"]])
    }

    @Test("Delete rules")
    func deleteRules() {
        var rules = PathRules()
        rules.include(["a", "b"], depth: nil)
        rules.include(["c"], depth: nil)

        rules.deleteRules(at: ["a"], depth: nil)

        #expect(!rules.isIncluded(["a", "b"]))
        #expect(rules.isIncluded(["c"]))
        #expect(rules.totalNumberOfRules == 1)

        rules.deleteAllRules()
        #expect(rules.isEmpty)
        #expect(!rules.hasRulesInTree)
    }
}
