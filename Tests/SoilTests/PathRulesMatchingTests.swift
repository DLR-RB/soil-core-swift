import Foundation
import Testing
@testable import Soil

@Suite("Path Rules: Matching")
struct PathRulesMatchingTests {

    @Test("Exact path")
    func subscribeToExactPath() throws {
        var tree = PathRules()
        let path: Path = ["a", "b", "c"]

        #expect(!tree.hasRulesInTree)
        #expect(tree.isEmpty)
        #expect(!tree.isIncluded(path))

        tree.include(path, depth: 0)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(tree.isIncluded(path))
    }

    @Test("Ancestor path")
    func subscribeToAncestorPath() throws {
        var tree = PathRules()

        let path: Path = ["a", "b", "c"]

        #expect(!tree.hasRulesInTree)
        #expect(tree.isEmpty)
        #expect(!tree.isIncluded(path))

        tree.include(["a", "b"], depth: 1)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(tree.isIncluded(path))
    }

    @Test("Ancestor path (no depth)")
    func subscribeToAncestorPathNoDepth() throws {
        var tree = PathRules()
        let path: Path = ["a", "b", "c"]

        #expect(!tree.hasRulesInTree)
        #expect(tree.isEmpty)
        #expect(!tree.isIncluded(path))

        tree.include(["a"], depth: nil)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(tree.isIncluded(path))
    }

    @Test("Exclude exact path")
    func excludeExactPath() throws {
        var tree = PathRules()
        let path: Path = ["a", "b", "c"]

        #expect(!tree.hasRulesInTree)
        #expect(tree.isEmpty)
        #expect(!tree.isIncluded(path))

        tree.include(["a"], depth: nil)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(tree.isIncluded(path))

        tree.exclude(path, depth: 0)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(!tree.isIncluded(path))
    }

    @Test("Exclude ancestor path")
    func excludeAncestorPath() throws {
        var tree = PathRules()
        let path: Path = ["a", "b", "c"]

        tree.include(["a"], depth: nil)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(tree.isIncluded(path))

        tree.exclude(["a", "b"], depth: 1)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(!tree.isIncluded(path))
    }

    @Test("Exclude irrelevant ancestor path")
    func excludeIrrelevantAncestorPath() throws {
        var tree = PathRules()
        let path: Path = ["a", "b", "c"]

        tree.include([], depth: nil)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(tree.isIncluded(path))

        tree.exclude(["a"], depth: 1)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(tree.isIncluded(path))
    }

    @Test("Override exclusion")
    func testOverrideExclusion() throws {
        var tree = PathRules()
        let path: Path = ["a", "b", "c"]

        tree.include([], depth: nil)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(tree.isIncluded(path))

        tree.exclude(["a"], depth: 2)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(!tree.isIncluded(path))

        tree.include(path, depth: nil)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(tree.isIncluded(path))
    }

    @Test("Delete subscription rules")
    func testRemoveSubscriptionRules() throws {
        var tree = PathRules()
        let path: Path = ["a", "b"]

        tree.include(path, depth: nil)

        #expect(tree.hasRulesInTree)
        #expect(!tree.isEmpty)
        #expect(tree.isIncluded(path))

        tree.deleteRules(at: path, depth: nil)

        #expect(!tree.hasRulesInTree)
        #expect(tree.isEmpty)
        #expect(!tree.isIncluded(path))
    }

    @Test("Multiple rules for path")
    func multipleRulesForPath() {
        var tree = PathRules()
        let subPath: Path = ["a"]
        let path: Path = ["a", "b"]

        // Create multiple rules for path "a"
        tree.include(subPath, depth: nil)
        #expect(tree.isIncluded(path))

        tree.exclude(subPath, depth: 3)
        #expect(!tree.isIncluded(path))

        tree.include(subPath, depth: 2)
        #expect(tree.isIncluded(path))

        tree.exclude(subPath, depth: 2)
        #expect(!tree.isIncluded(path))

        tree.include(subPath, depth: 1)
        #expect(tree.isIncluded(path))

        tree.exclude(subPath, depth: 1)
        #expect(!tree.isIncluded(path))

        // Does not match the path
        tree.include(subPath, depth: 0)
        #expect(!tree.isIncluded(path))

        // Add rules for the exact path, which should override previous ones
        tree.include(path, depth: nil)
        #expect(tree.isIncluded(path))

        tree.exclude(path, depth: nil)
        #expect(!tree.isIncluded(path))

        tree.include(path, depth: 2)
        #expect(tree.isIncluded(path))

        tree.exclude(path, depth: 2)
        #expect(!tree.isIncluded(path))

        tree.include(path, depth: 1)
        #expect(tree.isIncluded(path))

        tree.exclude(path, depth: 1)
        #expect(!tree.isIncluded(path))

        tree.exclude(path, depth: 0)
        #expect(!tree.isIncluded(path))
    }

    // MARK: Rule bookkeeping

    @Test("Rule counts")
    func ruleCounts() {
        var tree = PathRules()
        #expect(tree.numberOfRules == 0)
        #expect(tree.totalNumberOfRules == 0)
        #expect(tree.numberOfNodes == 1)

        tree.include([], depth: nil)
        tree.include(["a"], depth: 1)
        tree.exclude(["a", "b"], depth: 0)
        tree.include(["a", "b", "c"], depth: 2)

        #expect(tree.numberOfRules == 1)
        #expect(tree.totalNumberOfRules == 4)
        #expect(tree.numberOfNodes == 4)
    }

    @Test("Duplicate rules are ignored")
    func duplicateRules() {
        var tree = PathRules()
        tree.include(["a"], depth: 1)
        tree.include(["a"], depth: 1)
        tree.exclude(["a"], depth: 2)
        tree.exclude(["a"], depth: 2)
        #expect(tree.totalNumberOfRules == 2)
    }

    @Test("Opposite rule with same depth replaces rule")
    func oppositeRuleReplaces() {
        var tree = PathRules()
        let path: Path = ["a"]

        tree.include(path, depth: nil)
        tree.exclude(path, depth: nil)
        #expect(tree.totalNumberOfRules == 1)
        #expect(!tree.isIncluded(path))

        tree.include(path, depth: nil)
        #expect(tree.totalNumberOfRules == 1)
        #expect(tree.isIncluded(path))
    }

    // MARK: Depth handling

    @Test("Inclusion depth limits")
    func inclusionDepthLimits() {
        var tree = PathRules()
        tree.include(["a"], depth: 1)

        #expect(!tree.isIncluded([]))
        #expect(tree.isIncluded(["a"]))
        #expect(tree.isIncluded(["a", "b"]))
        #expect(!tree.isIncluded(["a", "b", "c"]))
        #expect(!tree.isIncluded(["x"]))
        #expect(!tree.isIncluded(["x", "b"]))
    }

    @Test("Root inclusion with depth")
    func rootInclusionDepth() {
        var tree = PathRules()
        tree.include([], depth: 2)

        #expect(tree.isIncluded([]))
        #expect(tree.isIncluded(["a"]))
        #expect(tree.isIncluded(["a", "b"]))
        #expect(!tree.isIncluded(["a", "b", "c"]))
    }

    @Test("Rule on sibling does not affect path")
    func siblingRule() {
        var tree = PathRules()
        tree.include([], depth: nil)
        tree.exclude(["a", "x"], depth: nil)

        #expect(tree.isIncluded(["a", "b"]))
        #expect(!tree.isIncluded(["a", "x"]))
        #expect(!tree.isIncluded(["a", "x", "y"]))
    }

    @Test("Smaller depth wins at the same node")
    func smallerDepthWins() {
        var tree = PathRules()
        tree.exclude(["a"], depth: 1)
        tree.include(["a"], depth: 3)

        #expect(!tree.isIncluded(["a"]))
        #expect(!tree.isIncluded(["a", "b"]))
        #expect(tree.isIncluded(["a", "b", "c"]))
        #expect(tree.isIncluded(["a", "b", "c", "d"]))
        #expect(!tree.isIncluded(["a", "b", "c", "d", "e"]))
    }

    // MARK: Deletion

    @Test("Delete rules keeps other branches")
    func deleteRulesKeepsOtherBranches() {
        var tree = PathRules()
        tree.include(["a", "b"], depth: nil)
        tree.include(["a", "c"], depth: nil)

        tree.deleteRules(at: ["a", "b"], depth: nil)

        #expect(!tree.isIncluded(["a", "b"]))
        #expect(tree.isIncluded(["a", "c"]))
        #expect(tree.existingNode(for: ["a", "b"]) == nil)
        #expect(tree.existingNode(for: ["a", "c"]) != nil)
        #expect(tree.numberOfNodes == 3)
    }

    @Test("Delete rules with depth keeps deeper rules")
    func deleteRulesWithDepth() {
        var tree = PathRules()
        tree.include(["a"], depth: nil)
        tree.include(["a", "b"], depth: nil)
        tree.include(["a", "b", "c"], depth: nil)

        tree.deleteRules(at: ["a"], depth: 1)

        #expect(tree.totalNumberOfRules == 1)
        #expect(!tree.isIncluded(["a"]))
        #expect(!tree.isIncluded(["a", "b"]))
        #expect(tree.isIncluded(["a", "b", "c"]))
        #expect(tree.existingNode(for: ["a", "b", "c"]) != nil)
    }

    @Test("Delete rules on non-existing path")
    func deleteRulesMissingPath() {
        var tree = PathRules()
        tree.include(["a"], depth: nil)

        tree.deleteRules(at: ["x", "y"], depth: nil)

        #expect(tree.totalNumberOfRules == 1)
        #expect(tree.isIncluded(["a"]))
    }

    @Test("Delete rules keeps ancestors with rules")
    func deleteRulesKeepsAncestorsWithRules() {
        var tree = PathRules()
        tree.include(["a"], depth: 0)
        tree.include(["a", "b", "c"], depth: nil)

        tree.deleteRules(at: ["a", "b", "c"], depth: nil)

        #expect(tree.existingNode(for: ["a", "b"]) == nil)
        #expect(tree.existingNode(for: ["a"]) != nil)
        #expect(tree.isIncluded(["a"]))
        #expect(tree.numberOfNodes == 2)
    }

    // MARK: Reduction

    private func sampleTree() -> ImmutableSampleTree {
        ImmutableSampleTree(
            value: .string("a"),
            children: [
                "b": ImmutableSampleTree(
                    value: .string("b"),
                    children: [
                        "c": ImmutableSampleTree(
                            value: .string("c"),
                            children: [
                                "d": ImmutableSampleTree(value: .string("d"))
                            ])
                    ]),
                "x": ImmutableSampleTree(value: .string("x"))
            ])
    }

    @Test("Reduce respects depth below nodes without rules")
    func reduceDepthBelowNodesWithoutRules() throws {
        var tree = PathRules()
        tree.include([], depth: 1)

        let reduced = try #require(tree.reduce(sampleTree(), at: []))
        #expect(reduced.samples.count == 1)
        let b = try #require(reduced.children["b"])
        #expect(b.samples.count == 1)
        #expect(b.children.isEmpty)
        #expect(reduced.children["x"] != nil)
    }

    @Test("Reduce at sub path uses root rule depth")
    func reduceAtSubPathRootDepth() throws {
        var tree = PathRules()
        tree.include([], depth: 2)

        // The tree is located at path "a", so "a" and "b" are included
        let reduced = try #require(tree.reduce(sampleTree(), at: ["a"]))
        #expect(reduced.samples.count == 1)
        let b = try #require(reduced.children["b"])
        #expect(b.samples.count == 1)
        #expect(b.children.isEmpty)
        #expect(reduced.children["x"] != nil)
    }

    @Test("Reduce at path with existing rule node")
    func reduceAtExistingNode() throws {
        var tree = PathRules()
        tree.include([], depth: 2)
        tree.exclude(["a", "x"], depth: nil)

        let reduced = try #require(tree.reduce(sampleTree(), at: ["a"]))
        #expect(reduced.samples.count == 1)
        #expect(reduced.children["x"] == nil)
        let b = try #require(reduced.children["b"])
        #expect(b.samples.count == 1)
        #expect(b.children.isEmpty)
    }

    @Test("Reduce at path below inclusion")
    func reduceBelowInclusion() throws {
        var tree = PathRules()
        tree.include(["p"], depth: 2)

        // Tree located at "p/a": "a" is depth 1, "b" depth 2, "c" depth 3
        let reduced = try #require(tree.reduce(sampleTree(), at: ["p", "a"]))
        #expect(reduced.samples.count == 1)
        let b = try #require(reduced.children["b"])
        #expect(b.samples.count == 1)
        #expect(b.children.isEmpty)
    }

    @Test("Reduce without matching rules")
    func reduceWithoutRules() {
        var tree = PathRules()
        tree.include(["other"], depth: nil)
        #expect(tree.reduce(sampleTree(), at: ["a"]) == nil)
    }

    @Test("Reduce matches isIncluded")
    func reduceMatchesIsIncluded() {
        var tree = PathRules()
        tree.include([], depth: 3)
        tree.exclude(["a", "b"], depth: 0)
        tree.include(["a", "b", "c"], depth: nil)
        tree.exclude(["a", "x"], depth: nil)

        let reduced = tree.reduce(sampleTree(), at: ["a"])

        func check(_ node: (any SampleTree)?, original: any SampleTree, path: Path) {
            let hasSamples = !(node?.samples.isEmpty ?? true)
            #expect(hasSamples == tree.isIncluded(path), "Mismatch at \(path)")
            for (name, child) in original.children {
                check(node?.children[name], original: child, path: Path(path.components + [name]))
            }
        }
        check(reduced, original: sampleTree(), path: ["a"])
    }
}
