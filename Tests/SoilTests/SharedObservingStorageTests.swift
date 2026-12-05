import Foundation
import Testing
@testable import Soil

@Suite("Shared observing storage")
struct SharedObservingStorageTests {

    @Test("Clients only receive subscribed data")
    func separateSubscriptions() async throws {
        let storage = InMemoryStorage()
        let shared = SharedObservingStorage(wrapping: storage)
        let clientA = await shared.makeClient()
        let clientB = await shared.makeClient()

        let receiverA = RecordingReceiver()
        let receiverB = RecordingReceiver()
        await clientA.setReceiver(receiverA).wait()
        await clientB.setReceiver(receiverB).wait()
        await clientA.include(["a"], depth: 0).wait()
        await clientB.include(["b"], depth: 0).wait()

        await clientA.accept(.integer(1), for: ["a"]).wait()
        await clientA.accept(.integer(2), for: ["b"]).wait()

        #expect(await receiverA.waitForCount(1))
        #expect(await receiverB.waitForCount(1))
        // Give time for any wrongly distributed data to arrive
        try await Task.sleep(for: .milliseconds(50))

        let receivedA = await receiverA.received
        let receivedB = await receiverB.received
        #expect(receivedA.map(\.path) == [["a"]])
        #expect(receivedA.map(\.value) == [.integer(1)])
        #expect(receivedB.map(\.path) == [["b"]])
        #expect(receivedB.map(\.value) == [.integer(2)])

        // Data is stored once in the shared storage
        #expect(await storage.currentSample(for: ["a"])?.value == .integer(1))
        #expect(await storage.currentSample(for: ["b"])?.value == .integer(2))
    }

    @Test("Clients read from the shared storage")
    func readThroughClient() async throws {
        let shared = SharedObservingStorage(wrapping: InMemoryStorage())
        let writer = await shared.makeClient()
        let reader = await shared.makeClient()

        await writer.accept(.integer(42), for: ["x"]).wait()

        let tree = await reader.tree(for: ["x"], from: nil, to: nil, depth: 0, limitPerNode: nil)
        #expect(tree.samples.map(\.value) == [.integer(42)])
    }

    @Test("Deallocated clients are removed")
    func clientRemoval() async throws {
        let shared = SharedObservingStorage(wrapping: InMemoryStorage())
        weak var weakClient: SharedObservingStorage.Client?
        do {
            let client = await shared.makeClient()
            weakClient = client
            #expect(await shared.clientCount == 1)
        }
        #expect(weakClient == nil)

        // Removal is scheduled asynchronously
        let deadline = ContinuousClock.now + .seconds(1)
        while await shared.clientCount > 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await shared.clientCount == 0)
    }

    @Test("Slow receivers don't block other clients")
    func slowReceiver() async throws {
        let shared = SharedObservingStorage(wrapping: InMemoryStorage())
        let slowClient = await shared.makeClient()
        let fastClient = await shared.makeClient()

        let gate = Gate()
        let slowReceiver = RecordingReceiver(gate: gate)
        let fastReceiver = RecordingReceiver()
        await slowClient.setReceiver(slowReceiver).wait()
        await fastClient.setReceiver(fastReceiver).wait()
        await slowClient.include(["a"], depth: 0).wait()
        await fastClient.include(["a"], depth: 0).wait()

        // Writing completes, although the slow receiver is blocked
        await fastClient.accept(.integer(1), for: ["a"]).wait()
        await fastClient.accept(.integer(2), for: ["a"]).wait()

        #expect(await fastReceiver.waitForCount(2))
        #expect(await slowReceiver.received.isEmpty)

        await gate.open()
        #expect(await slowReceiver.waitForCount(2))
        #expect(await slowReceiver.received.map(\.value) == [.integer(1), .integer(2)])
    }

    @Test("Data is delivered in order")
    func deliveryOrder() async throws {
        let shared = SharedObservingStorage(wrapping: InMemoryStorage())
        let client = await shared.makeClient()
        let receiver = RecordingReceiver()
        await client.setReceiver(receiver).wait()
        await client.include(["a"], depth: 0).wait()

        let values = (0..<50).map { Value.integer($0) }
        for value in values {
            await client.accept(value, for: ["a"]).wait()
        }

        #expect(await receiver.waitForCount(values.count))
        #expect(await receiver.received.map(\.value) == values)
    }
}

/// Blocks until opened
private actor Gate {

    private var isOpen = false

    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else {
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// Records the newest value of each received tree, optionally waiting for a gate before accepting
private actor RecordingReceiver: Receiver {

    private let gate: Gate?

    private(set) var received: [(path: Path, value: Value?)] = []

    init(gate: Gate? = nil) {
        self.gate = gate
    }

    nonisolated func accept(_ tree: any SampleTree, for path: Path) -> any Request {
        AsyncRequest {
            await self.gate?.wait()
            await self.record(tree, for: path)
        }
    }

    private func record(_ tree: any SampleTree, for path: Path) {
        received.append((path, tree.samples.first?.value))
    }

    /// Wait until a number of trees were received, or the timeout is reached
    func waitForCount(_ count: Int, timeout: Duration = .seconds(1)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while received.count < count, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return received.count >= count
    }
}
