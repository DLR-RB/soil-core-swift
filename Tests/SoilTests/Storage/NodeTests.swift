import Foundation
import Testing
@testable import Soil

private struct Position: Codable, Equatable, SampleTreeConvertible {
    var x: Double
    var y: Double
}

/// A receiver node forwarding all trees to a receiver at a fixed path
private struct ForwardingNode: ReceiverNode {

    let receiver: CollectingReceiver

    let path: Path

    func accept(_ tree: SampleTree) -> any Request {
        receiver.accept(tree, for: path)
    }
}

private func time(_ seconds: Double) -> Timestamp {
    .init(timeIntervalSince1970: seconds)
}

@Suite("Storage nodes")
struct NodeTests {

    /// Create a storage with samples at the given times for the paths `[]`, `["a"]` and `["a", "b"]`
    private func makeStorage(times: [Double] = [1, 2, 3]) async -> InMemoryStorage {
        let storage = InMemoryStorage()
        for path: Path in [[], ["a"], ["a", "b"]] {
            for t in times {
                await storage.accept(.integer(Int(t)), for: path, at: time(t)).wait()
            }
        }
        return storage
    }

    @Test("Receiver node convenience functions")
    func receiverNode() async throws {
        let receiver = CollectingReceiver()
        let node = ForwardingNode(receiver: receiver, path: ["node"])

        await node.accept(.integer(1), at: time(1)).wait()
        await node.accept(Sample(value: .integer(2))).wait()
        await node.accept([Sample(value: .integer(3)), Sample(value: .integer(4))]).wait()
        try await node.accept("text", at: time(5)).wait()
        try await node.accept(tree: Position(x: 1, y: 2), at: time(6)).wait()
        try await node.accept(tree: Position(x: 3, y: 4)).wait()

        let received = receiver.received
        #expect(received.count == 6)
        #expect(received.allSatisfy { $0.path == ["node"] })
        #expect(received[0].tree.samples == [Sample(value: .integer(1), timestamp: time(1))])
        #expect(received[1].tree.samples == [Sample(value: .integer(2))])
        #expect(received[2].tree.samples.count == 2)
        #expect(received[3].tree.samples == [Sample(value: .string("text"), timestamp: time(5))])
        // The timestamp is applied to all samples of the tree
        #expect(received[4].tree.children["x"]?.samples == [Sample(value: .double(1), timestamp: time(6))])
        #expect(received[5].tree.children["y"]?.samples == [Sample(value: .double(4))])
    }

    @Test("Receiver accepts trees at the root")
    func receiverRoot() async {
        let receiver = CollectingReceiver()
        await receiver.accept(SampleTree(value: .integer(1))).wait()
        #expect(receiver.received.first?.path == [])
    }

    @Test("Sample before or at a time")
    func sampleBeforeOrAt() async {
        let storage = await makeStorage()
        #expect(await storage.sample(for: ["a"], beforeOrAt: time(2.5))?.value == .integer(2))
        #expect(await storage.sample(for: ["a"], beforeOrAt: time(2))?.value == .integer(2))
        #expect(await storage.sample(beforeOrAt: time(10))?.value == .integer(3))
        #expect(await storage.sample(for: ["a"], beforeOrAt: time(0.5)) == nil)
    }

    @Test("Deleting from storage")
    func storageDelete() async {
        let storage = await makeStorage()
        // Delete the oldest sample everywhere
        await storage.delete(from: nil, to: time(1), depth: nil).wait()
        #expect(await storage.samples(for: ["a", "b"]).count == 2)
        // Delete only at the root
        await storage.delete(path: [], from: nil, to: time(2), depth: 0).wait()
        #expect(await storage.samples().count == 1)
        #expect(await storage.samples(for: ["a"]).count == 2)
    }

    @Test("Deleting with generic storage nodes")
    func storageNodeDelete() async {
        let storage = await makeStorage()
        let node = storage.node(at: ["a"])

        // Delete relative to the node
        await node.delete(path: ["b"], from: nil, to: time(1), depth: 0, limitPerNode: nil).wait()
        #expect(await storage.samples(for: ["a", "b"]).count == 2)
        #expect(await storage.samples(for: ["a"]).count == 3)

        // Delete at the node and below
        await node.delete(from: nil, to: time(2), depth: nil).wait()
        #expect(await storage.samples(for: ["a"]).count == 1)
        #expect(await storage.samples(for: ["a", "b"]).count == 1)

        // Delete at the node with a limit
        await node.delete(from: nil, to: nil, depth: 0, limitPerNode: 1).wait()
        #expect(await storage.samples(for: ["a"]).isEmpty)
        #expect(await storage.samples(for: ["a", "b"]).count == 1)
        // The root is unaffected
        #expect(await storage.samples().count == 3)
    }

    @Test("Deleting with value storage nodes")
    func valueNodeDelete() async throws {
        let storage = await makeStorage()
        let node = storage.valueNode(at: ["a"], as: Int.self)
        #expect(node.path == ["a"])
        #expect(await node.value() == 3)

        await node.delete(from: nil, to: nil, depth: 0, limitPerNode: 1).wait()
        #expect(await storage.samples(for: ["a"]).count == 2)

        // Default implementation of `AnyStorageNode`
        await node.delete(from: nil, to: nil, depth: 0).wait()
        #expect(await node.value() == nil)
        #expect(await storage.samples(for: ["a", "b"]).count == 3)

        let child = node.child(named: "b")
        #expect(child.path == ["a", "b"])
        #expect(await child.value(as: Int.self) == 3)
    }

    @Test("Tree storage nodes")
    func treeNode() async throws {
        let storage = InMemoryStorage()
        let node = storage.treeNode(at: ["robot"], as: Position.self)
        try await node.set(Position(x: 1, y: 2), at: time(1)).wait()
        try await node.set(Position(x: 3, y: 4), at: time(2)).wait()
        #expect(await node.value() == Position(x: 3, y: 4))

        let child = node.child(named: "x")
        #expect(child.path == ["robot", "x"])
        #expect(await child.value(as: Double.self) == 3)

        // Delete the newest samples
        await node.delete(from: time(1), to: nil, depth: nil, limitPerNode: nil).wait()
        #expect(await node.value() == Position(x: 1, y: 2))

        // A null value can't be converted
        await node.setNull().wait()
        #expect(await storage.currentValue(for: ["robot"]) == .null)
    }
}
