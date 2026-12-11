import Foundation
import Testing
@testable import Soil

/**
 Tests for the functions of connection components that are forwarded to the wrapped components,
 and for error handling in the transport layers.
 */
@Suite("Connection forwarding")
struct ConnectionForwardingTests {

    /// Wait until a condition is met, or fail after a timeout
    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<100 {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Condition not met in time")
    }

    @Test("Stream with framing and encoding")
    func streamFramingAndEncoding() async throws {
        let stream = await BidirectionalStream()
        let one = await stream.one.apply(framing: SyncByteLengthFraming(), encoding: JsonMessageEncoding())
        let two = await stream.two.apply(framing: SyncByteLengthFraming(), encoding: JsonMessageEncoding())
        let receiver = RecordingMessageReceiver()
        await two.setReceiver(receiver).wait()

        await one.send(message: .value(.integer(1), for: ["a"])).wait()
        try await waitUntil { await receiver.getCount() == 1 }
        #expect(await receiver.messages == [.value(.integer(1), for: ["a"])])
    }

    @Test("Decoded connection drops invalid frames and logs errors")
    func decodedConnectionErrors() async throws {
        let frames = await BidirectionalConnection()
        let log = CollectingReceiver()
        let logger = SimpleLogger(path: [], receiver: log, level: .trace)
        let connection = await DecodedConnection(wrapping: frames.two, encoding: JsonMessageEncoding(), logger: logger, pendingMessageLimit: 1)
        #expect(await connection.isOpen())
        await connection.onClose { }

        let encoded = try JsonMessageEncoding().encode(.request(["a"]))

        // The buffer holds a single message
        await frames.one.send(message: encoded).wait()
        await frames.one.send(message: encoded).wait()
        #expect(log.received.map(\.path) == [["warning"]])

        // Invalid data is not delivered
        await frames.one.send(message: Data([0x01, 0x02])).wait()
        #expect(log.received.map(\.path).last == ["error"])

        let receiver = RecordingMessageReceiver()
        await connection.setReceiver(receiver).wait()
        #expect(await connection.getReceiver() === receiver)
        #expect(await receiver.messages == [.request(["a"])])
        #expect(log.received.count == 3)

        // Messages without a receiver are dropped
        await connection.setReceiver(nil).wait()
        await frames.one.send(message: encoded).wait()
        #expect(await receiver.getCount() == 1)
        #expect(log.received.count == 4)
    }

    @Test("Message splitter forwards connection state")
    func splitterConnection() async throws {
        let connection = RecordingMessageConnection()
        let log = CollectingReceiver()
        let logger = SimpleLogger(path: [], receiver: log, level: .trace)
        let splitter = await DataMessageSplitter(wrapping: connection, logger: logger, pendingMessageLimit: 0)
        #expect(await splitter.isOpen())
        await splitter.onClose { }
        await splitter.close().wait()

        // Only a single warning is logged for missing receivers
        await connection.receive(.request(["a"]))
        await connection.receive(.request(["a"]))
        #expect(log.received.count == 1)

        let receiver = RecordingMessageReceiver()
        await splitter.setReceiver(receiver).wait()
        await connection.receive(.request(["a"]))
        #expect(await receiver.getCount() == 1)
    }

    @Test("Hosted and remote observable storage")
    func observableStorage() async throws {
        let connection = await BidirectionalConnection()

        let host = ObservingStorage(wrapping: InMemoryStorage())
        let connectionToClient = await DecodedConnection(wrapping: connection.one, encoding: JsonMessageEncoding())
        let hosted = await HostedObservableStorage(host: host, through: connectionToClient)

        let connectionToHost = await DecodedConnection(wrapping: connection.two, encoding: JsonMessageEncoding())
        let remote = await RemoteObservableStorage(connection: connectionToHost)
        #expect(await remote.connection is DecodedConnection)

        // Local access to the hosted storage
        await hosted.accept(SampleTree(value: .integer(1)), for: ["a"]).wait()
        #expect(await hosted.tree(for: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil).currentValue == .integer(1))
        await hosted.delete(path: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil).wait()
        #expect(await host.currentValue(for: ["a"]) == nil)

        // Remote access
        await remote.accept(SampleTree(value: .integer(2)), for: ["b"]).wait()
        try await waitUntil { await host.currentValue(for: ["b"]) == .integer(2) }
        #expect(await remote.tree(for: ["b"], from: nil, to: nil, depth: nil, limitPerNode: nil).currentValue == .integer(2))
        await remote.delete(path: ["b"], from: nil, to: nil, depth: nil, limitPerNode: nil).wait()
        try await waitUntil { await host.currentValue(for: ["b"]) == nil }

        // Subscriptions
        let receiver = CollectingReceiver()
        await remote.setReceiver(receiver).wait()
        #expect(await remote.getReceiver() as? CollectingReceiver === receiver)
        await remote.include(["c"], depth: nil).wait()
        let tree = SampleTree(value: .integer(3))
        #expect(await remote.reduce(tree, at: ["c"]) != nil)
        #expect(await remote.reduce(tree, at: ["d"]) == nil)

        _ = hosted
    }

    @Test("Shared observing storage clients")
    func sharedClients() async throws {
        let storage = InMemoryStorage()
        let shared = SharedObservingStorage(wrapping: storage)
        let client = await shared.makeClient()

        await client.accept(SampleTree(value: .integer(1)), for: ["a"]).wait()
        await client.delete(path: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil).wait()
        #expect(await storage.currentValue(for: ["a"]) == nil)

        let receiver = CollectingReceiver()
        await client.setReceiver(receiver).wait()
        #expect(await client.getReceiver() as? CollectingReceiver === receiver)

        await client.include(["a"], depth: nil).wait()
        await client.exclude(["a", "b"], depth: nil).wait()
        #expect(await client.isSubscribed(to: ["a", "c"]))
        #expect(await !client.isSubscribed(to: ["a", "b"]))
        #expect(await client.reduce(SampleTree(value: .integer(1)), at: ["a", "b"]) == nil)
        #expect(await client.reduce(SampleTree(value: .integer(1)), at: ["a", "c"]) != nil)

        await client.deleteRules(at: ["a", "b"], depth: nil).wait()
        #expect(await client.isSubscribed(to: ["a", "b"]))
    }
}
