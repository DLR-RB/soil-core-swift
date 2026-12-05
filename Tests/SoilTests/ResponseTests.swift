import Foundation
import Testing
@testable import Soil

/**
 A receiver that records all received trees synchronously.
 */
private final class CollectingReceiver: Receiver, @unchecked Sendable {

    private let lock = NSLock()

    private var _received: [(tree: any SampleTree, path: Path)] = []

    var received: [(tree: any SampleTree, path: Path)] {
        lock.withLock { _received }
    }

    func accept(_ tree: any SampleTree, for path: Path) -> any Request {
        lock.withLock { _received.append((tree, path)) }
        return CompletedRequest()
    }
}

/// Create a data message with a single sample, e.g. as part of a response
private func responseMessage(_ value: Int, at path: Path, id: Int? = 1, count: Int?) -> Message {
    .value(.integer(value), for: path, at: .init(timeIntervalSince1970: Double(value)), inResponseTo: id, withCount: count)
}

@Suite("Response progress")
struct ResponseProgressTests {

    @Test("No count never completes")
    func noCount() {
        var progress = ResponseProgress()
        #expect(!progress.isComplete)
        progress.didReceiveMessage(count: nil)
        progress.didReceiveMessage(count: nil)
        #expect(!progress.isComplete)
        #expect(progress.expectedMessages == nil)
    }

    @Test("Exact count completes")
    func exactCount() {
        var progress = ResponseProgress()
        progress.didReceiveMessage(count: 2)
        #expect(!progress.isComplete)
        progress.didReceiveMessage(count: 2)
        #expect(progress.isComplete)
    }

    @Test("Increasing estimate")
    func increasingEstimate() {
        var progress = ResponseProgress()
        progress.didReceiveMessage(count: 2)
        progress.didReceiveMessage(count: 3)
        #expect(!progress.isComplete)
        #expect(progress.expectedMessages == 3)
        progress.didReceiveMessage(count: 3)
        #expect(progress.isComplete)
    }

    @Test("Smaller count received later is ignored")
    func outOfOrderEstimate() {
        var progress = ResponseProgress()
        // The final count arrives before an earlier estimate
        progress.didReceiveMessage(count: 3)
        progress.didReceiveMessage(count: 2)
        #expect(!progress.isComplete)
        #expect(progress.expectedMessages == 3)
        progress.didReceiveMessage(count: nil)
        #expect(progress.isComplete)
    }

    @Test("Count only in some messages")
    func partialCount() {
        var progress = ResponseProgress()
        progress.didReceiveMessage(count: nil)
        progress.didReceiveMessage(count: nil)
        #expect(!progress.isComplete)
        progress.didReceiveMessage(count: 3)
        #expect(progress.isComplete)
    }

    @Test("Count of zero completes with the first message")
    func zeroCount() {
        var progress = ResponseProgress()
        progress.didReceiveMessage(count: 0)
        #expect(progress.isComplete)
    }
}

@Suite("Remote data forwarding")
struct RemoteDataForwarderTests {

    @Test("Messages without id are forwarded immediately")
    func noId() async {
        let receiver = CollectingReceiver()
        let forwarder = RemoteDataForwarder(receiver: receiver)

        await forwarder.accept(message: responseMessage(1, at: ["a"], id: nil, count: nil)).wait()
        await forwarder.accept(message: responseMessage(2, at: ["a"], id: nil, count: 5)).wait()

        #expect(receiver.received.count == 2)
        #expect(receiver.received.last?.tree.samples.first?.value == .integer(2))
    }

    @Test("Messages with id are dropped, since they are responses to unknown requests")
    func withId() async {
        let receiver = CollectingReceiver()
        let forwarder = RemoteDataForwarder(receiver: receiver)

        await forwarder.accept(message: responseMessage(1, at: ["a"], id: 1, count: 1)).wait()
        await forwarder.accept(message: responseMessage(2, at: ["a"], id: 2, count: nil)).wait()

        #expect(receiver.received.isEmpty)
    }

    @Test("Messages other than data messages are ignored")
    func otherMessages() async {
        let receiver = CollectingReceiver()
        let forwarder = RemoteDataForwarder(receiver: receiver)

        await forwarder.accept(message: .request(["a"])).wait()
        await forwarder.accept(message: .delete(["a"])).wait()

        #expect(receiver.received.isEmpty)
    }
}

@Suite("Remote requests")
struct RemoteRequestTests {

    /// Wait until the remote storage sent a request, and return its id
    private func waitForRequest(on connection: RecordingMessageConnection) async throws -> Int {
        for _ in 0..<100 {
            if let message = await connection.sentMessages.first(where: { $0.type == .request }) {
                return try #require(message.id)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("No request sent")
        throw CancellationError()
    }

    @Test("Responses with increasing estimate")
    func increasingEstimate() async throws {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 10)

        let task = Task {
            await storage.tree(for: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        // Each estimate is larger than the number of messages sent so far, except in the last message
        await connection.receive(responseMessage(1, at: ["a", "b"], id: id, count: 2))
        await connection.receive(responseMessage(2, at: ["a", "c"], id: id, count: 3))
        await connection.receive(responseMessage(3, at: ["a", "d"], id: id, count: 3))

        let tree = await task.value
        #expect(tree.children.count == 3)
        #expect(tree.totalNumberOfSamples == 3)
    }

    @Test("Responses without count complete after the timeout")
    func noCount() async throws {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 0.2)

        let task = Task {
            await storage.tree(for: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        await connection.receive(responseMessage(1, at: ["a"], id: id, count: nil))
        await connection.receive(responseMessage(2, at: ["a"], id: id, count: nil))

        let tree = await task.value
        #expect(tree.samples.count == 2)
    }

    @Test("Late responses after a timeout are ignored")
    func lateResponse() async throws {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 0.1)

        let task = Task {
            await storage.tree(for: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        // The request times out without a response
        let tree = await task.value
        #expect(tree.isEmpty)

        // A late response must not complete the request a second time
        await connection.receive(responseMessage(1, at: ["a"], id: id, count: 1))
    }

    @Test("Responses with negative depth")
    func negativeDepth() async throws {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 10)

        let task = Task {
            await storage.tree(for: ["a"], from: nil, to: nil, depth: -1, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        // A response below the path is rejected, since a negative depth is treated as zero
        await connection.receive(responseMessage(1, at: ["a", "b"], id: id, count: 1))
        await connection.receive(responseMessage(2, at: ["a"], id: id, count: 1))

        let tree = await task.value
        #expect(tree.samples.count == 1)
        #expect(tree.children.isEmpty)
    }
}
