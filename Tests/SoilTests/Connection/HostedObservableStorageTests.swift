import Testing
import Foundation
import Soil

@Suite("HostedObservableStorage")
struct HostedObservableStorageTests {

    @Test("Sets the receiver of the connection only once")
    func testSingleReceiverAssignment() async {
        let connection = HoldingMessageConnection()
        let hosted = await HostedObservableStorage(host: ObservingStorage(wrapping: InMemoryStorage()), through: connection)

        #expect(await connection.receiverAssignments == 1)
        #expect(await connection.getReceiver() as? HostedObservableStorage === hosted)
    }

    @Test("Data held by the connection reaches the storage")
    func testHeldDataMessage() async throws {
        let connection = HoldingMessageConnection()
        let storage = ObservingStorage(wrapping: InMemoryStorage())

        // Received before the hosted storage is created, so the connection holds it
        await connection.receive(.value(.integer(42), for: ["a"], at: Timestamp(timeIntervalSince1970: 1)))

        let hosted = await HostedObservableStorage(host: storage, through: connection)
        try await Task.sleep(for: .seconds(0.05))

        let tree = await storage.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: nil)
        #expect(tree.samples.map(\.value) == [.integer(42)])
        _ = hosted
    }

    @Test("Held write and read are answered with the written value")
    func testHeldWriteAndRead() async throws {
        let connection = HoldingMessageConnection()
        let storage = ObservingStorage(wrapping: InMemoryStorage())

        await connection.receive(.value(.integer(42), for: ["a"], at: Timestamp(timeIntervalSince1970: 1)))
        await connection.receive(.request(["a"], id: 7))

        let hosted = await HostedObservableStorage(host: storage, through: connection)
        try await Task.sleep(for: .seconds(0.05))

        let responses = await connection.sentMessages.filter { $0.id == 7 }
        #expect(responses.count == 1)
        #expect(responses.first?.data.samples.map(\.value) == [.integer(42)])
        _ = hosted
    }

    @Test("Held deletion is applied to the storage")
    func testHeldDeletion() async throws {
        let connection = HoldingMessageConnection()
        let storage = ObservingStorage(wrapping: InMemoryStorage())
        await storage.accept(.init(value: .integer(42), timestamp: Timestamp(timeIntervalSince1970: 1)), for: ["a"]).wait()

        await connection.receive(.delete(["a"]))

        let hosted = await HostedObservableStorage(host: storage, through: connection)
        try await Task.sleep(for: .seconds(0.05))

        #expect(await storage.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: nil).samples.isEmpty)
        _ = hosted
    }
}
