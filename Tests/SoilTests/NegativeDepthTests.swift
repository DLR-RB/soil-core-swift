import Testing
@testable import Soil

@Suite("Negative depth")
struct NegativeDepthTests {

    private func filledStorage() async -> InMemoryStorage {
        let storage = InMemoryStorage()
        await storage.accept(.integer(1), for: ["a"]).wait()
        await storage.accept(.integer(2), for: ["a", "b"]).wait()
        return storage
    }

    @Test("Read with negative depth only returns the path")
    func read() async {
        let storage = await filledStorage()
        let tree = await storage.tree(for: ["a"], from: nil, to: nil, depth: -1, limitPerNode: nil)
        #expect(tree.samples.count == 1)
        #expect(tree.children.isEmpty)
    }

    @Test("Delete with negative depth only deletes the path")
    func delete() async {
        let storage = await filledStorage()
        await storage.delete(path: ["a"], from: nil, to: nil, depth: -1).wait()
        #expect(await storage.currentValue(for: ["a"]) == nil)
        #expect(await storage.currentValue(for: ["a", "b"]) == .integer(2))
    }

    @Test("Subscription rules with negative depth")
    func subscriptionRules() {
        let tree = SubscriptionTree()
        tree.include(["a"], depth: -1)
        #expect(tree.isSubscribed(to: ["a"]))
        #expect(!tree.isSubscribed(to: ["a", "b"]))

        tree.include(["a", "b"], depth: nil)
        tree.exclude(["a"], depth: -2)
        #expect(!tree.isSubscribed(to: ["a"]))
        #expect(tree.isSubscribed(to: ["a", "b"]))
    }

    @Test("Deleting subscription rules with negative depth")
    func deleteRules() {
        let tree = SubscriptionTree()
        tree.include(["a"], depth: nil)
        tree.include(["a", "b"], depth: nil)
        tree.deleteRules(at: ["a"], depth: -1)
        #expect(!tree.isSubscribed(to: ["a"]))
        #expect(tree.isSubscribed(to: ["a", "b"]))
        #expect(tree.totalNumberOfRules == 1)
    }
}
