import Foundation
import Testing
@testable import Soil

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

    @Test("Waiting with unknown count")
    func unknownCount() {
        var progress = ResponseProgress()
        // No message received yet
        #expect(!progress.isWaitingWithUnknownCount)
        progress.didReceiveMessage(count: nil)
        #expect(progress.isWaitingWithUnknownCount)
        progress.didReceiveMessage(count: 3)
        #expect(!progress.isWaitingWithUnknownCount)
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

    @Test("Responses without count complete after the idle timeout")
    func noCount() async throws {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 10, idleTimeout: 0.2)
        let clock = ContinuousClock()
        let start = clock.now

        let task = Task {
            await storage.tree(for: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        await connection.receive(responseMessage(1, at: ["a"], id: id, count: nil))
        await connection.receive(responseMessage(2, at: ["a"], id: id, count: nil))

        let tree = await task.value
        #expect(tree.samples.count == 2)
        // Completed by the idle timeout, not the request timeout
        #expect(clock.now - start < .seconds(5))
    }

    @Test("Responses without count complete after the request timeout")
    func noCountRequestTimeout() async throws {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 0.2, idleTimeout: 10)

        let task = Task {
            await storage.tree(for: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        await connection.receive(responseMessage(1, at: ["a"], id: id, count: nil))
        await connection.receive(responseMessage(2, at: ["a"], id: id, count: nil))

        let tree = await task.value
        #expect(tree.samples.count == 2)
    }

    @Test("The idle timeout restarts with each message")
    func idleTimeoutRestarts() async throws {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 10, idleTimeout: 0.5)

        let task = Task {
            await storage.tree(for: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        // The messages together take longer than the idle timeout, but each arrives within it
        await connection.receive(responseMessage(1, at: ["a"], id: id, count: nil))
        try await Task.sleep(for: .milliseconds(300))
        await connection.receive(responseMessage(2, at: ["a"], id: id, count: nil))
        try await Task.sleep(for: .milliseconds(300))
        await connection.receive(responseMessage(3, at: ["a"], id: id, count: nil))

        let tree = await task.value
        #expect(tree.samples.count == 3)
    }

    @Test("The idle timeout is not used if the count is known")
    func idleTimeoutWithCount() async throws {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 10, idleTimeout: 0.1)

        let task = Task {
            await storage.tree(for: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        await connection.receive(responseMessage(1, at: ["a"], id: id, count: 2))
        try await Task.sleep(for: .milliseconds(300))
        await connection.receive(responseMessage(2, at: ["a"], id: id, count: 2))

        let tree = await task.value
        #expect(tree.samples.count == 2)
    }

    @Test("A count received later replaces the idle timeout")
    func lateCount() async throws {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 10, idleTimeout: 0.1)

        let task = Task {
            await storage.tree(for: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        await connection.receive(responseMessage(1, at: ["a"], id: id, count: nil))
        await connection.receive(responseMessage(2, at: ["a"], id: id, count: 3))
        try await Task.sleep(for: .milliseconds(300))
        await connection.receive(responseMessage(3, at: ["a"], id: id, count: 3))

        let tree = await task.value
        #expect(tree.samples.count == 3)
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

    /// Send a request for the interval, respond with samples at times 1 to 5 (and without timestamp), and return the received times
    private func requestedTimes(from start: Double?, to end: Double?) async throws -> [Double?] {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 10)

        let task = Task {
            await storage.tree(for: ["a"], from: start.map(Timestamp.init(timeIntervalSince1970:)), to: end.map(Timestamp.init(timeIntervalSince1970:)), depth: nil, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        let samples = (1...5).map { Sample(value: .integer($0), timeIntervalSince1970: Double($0)) } + [Sample(value: .integer(0))]
        await connection.receive(.samples(samples, for: ["a"], inResponseTo: id, totalMessages: 1))

        let tree = await task.value
        return tree.samples.map { $0.timestamp?.timeIntervalSince1970 }.sorted { ($0 ?? .infinity) < ($1 ?? .infinity) }
    }

    @Test("Samples outside of the requested interval are dropped")
    func requestedInterval() async throws {
        #expect(try await requestedTimes(from: nil, to: nil) == [1, 2, 3, 4, 5, nil])
        // Start is exclusive
        #expect(try await requestedTimes(from: 2, to: nil) == [3, 4, 5, nil])
        // End is inclusive, samples without timestamp are treated as "now"
        #expect(try await requestedTimes(from: nil, to: 3) == [1, 2, 3])
        #expect(try await requestedTimes(from: 2, to: 4) == [3, 4])
        // Reversed interval
        #expect(try await requestedTimes(from: 4, to: 2) == [2, 3])
        #expect(try await requestedTimes(from: 3, to: 3) == [])
    }

    @Test("Responses outside of the requested path or depth are rejected")
    func requestedPath() async throws {
        let connection = RecordingMessageConnection()
        let storage = await RemoteStorage(connection: connection, requestTimeout: 10)

        let task = Task {
            await storage.tree(for: ["a"], from: nil, to: nil, depth: 1, limitPerNode: nil)
        }
        let id = try await waitForRequest(on: connection)

        // Wrong path
        await connection.receive(responseMessage(1, at: ["b"], id: id, count: 2))
        // Too deep
        await connection.receive(responseMessage(2, at: ["a", "b", "c"], id: id, count: 2))
        // Deeper parts of the tree are dropped
        let tree = SampleTree(value: .integer(3), children: ["c": SampleTree(value: .integer(4))])
        await connection.receive(.tree(tree, for: ["a", "b"], inResponseTo: id, totalMessages: 2))
        await connection.receive(responseMessage(5, at: ["a"], id: id, count: 2))

        let result = await task.value
        #expect(result.currentValue == .integer(5))
        #expect(result.children.keys.sorted() == ["b"])
        #expect(result.children["b"]?.currentValue == .integer(3))
        #expect(result.children["b"]?.children.isEmpty == true)
    }
}
