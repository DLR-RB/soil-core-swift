import Foundation
import Testing
@testable import Soil

@Suite("Paths")
struct PathTests {

    @Test("Creation")
    func creation() {
        let path: Path = ["a", "b"]
        #expect(Path(["a", "b"]) == path)
        #expect(Path(["a", "b", "c"].dropLast()) == path)
        #expect(Path() == [])
        #expect(path.components == ["a", "b"])
    }

    @Test("Mutation")
    func mutation() {
        var path: Path = ["a", "b", "c"]
        path[1] = "x"
        #expect(path == ["a", "x", "c"])
        path[0..<2] = ["y", "z"]
        #expect(path == ["y", "z", "c"])
        #expect(Array(path[1..<3]) == ["z", "c"])
        path.reserveCapacity(10)
        path.append("d")
        path.removeFirst()
        #expect(path == ["z", "c", "d"])
        #expect(path + ["e"] == ["z", "c", "d", "e"])
    }

    @Test("Prefixes")
    func prefixes() {
        let path: Path = ["a", "b", "c"]
        #expect(path.hasPrefix([]))
        #expect(path.hasPrefix(["a", "b"]))
        #expect(!path.hasPrefix(["b"]))
        #expect(!path.hasPrefix(["a", "b", "c", "d"]))

        #expect(path.removing(prefix: ["a"]) == ["b", "c"])
        #expect(path.removing(prefix: path) == [])
        #expect(path.removing(prefix: []) == path)
        // Paths without the prefix are unchanged
        #expect(path.removing(prefix: ["b"]) == path)
    }

    @Test("Common prefix")
    func commonPrefix() {
        let path: Path = ["a", "b", "c"]
        #expect(path.commonPrefix(with: ["a", "b", "d"]) == ["a", "b"])
        #expect(path.commonPrefix(with: ["a"]) == ["a"])
        #expect(path.commonPrefix(with: ["a", "b", "c", "d"]) == path)
        #expect(path.commonPrefix(with: ["b"]) == [])
        #expect(path.commonPrefix(with: []) == [])

        let (prefix, remainder, other) = path.extractCommonPrefix(with: ["a", "x", "y"])
        #expect(prefix == ["a"])
        #expect(remainder == ["b", "c"])
        #expect(other == ["x", "y"])
    }

    @Test("Sorting")
    func sorting() {
        #expect(Path(["a", "b"]) < ["b"])
        #expect(Path(["a", "b"]) < ["a", "c"])
        #expect(Path(["a", "b"]) < ["a", "b", "c"])
        #expect(!(Path(["a", "b"]) < ["a", "b"]))
        #expect(Path([]) < ["a"])
        #expect([Path(["b"]), ["a", "c"], ["a"]].sorted() == [["a"], ["a", "c"], ["b"]])
    }

    @Test("Description")
    func description() {
        #expect(Path(["a", "b"]).description == "/a/b")
        #expect(Path().description == "/")
    }

    @Test("Codable")
    func codable() throws {
        let path: Path = ["a", "b"]
        let json = try JSONEncoder().encode(path)
        #expect(String(decoding: json, as: UTF8.self) == #"["a","b"]"#)
        #expect(try JSONDecoder().decode(Path.self, from: json) == path)
    }

    @Test("Existing nodes along a path")
    func existingNodes() {
        let tree = SampleTree(children: [
            "a": SampleTree(samples: [Sample(value: 1)], children: [
                "b": SampleTree(samples: [Sample(value: 2)])
            ])
        ])
        // Includes the root node
        #expect(tree.existingNodes(for: []).count == 1)
        #expect(tree.existingNodes(for: ["a", "b"]).map(\.currentValue) == [nil, 1, 2])
        // Stops at the first missing node
        #expect(tree.existingNodes(for: ["a", "x", "b"]).map(\.currentValue) == [nil, 1])
        #expect(tree.existingNodes(for: ["x"]).count == 1)
    }
}
