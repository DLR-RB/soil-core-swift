import Foundation
import Testing
import Soil
import SoilSocket

/// Collects all received bytes
actor ByteCollector: StreamReceiver {

    private(set) var bytes: [UInt8] = []

    private let delay: Duration?

    init(delay: Duration? = nil) {
        self.delay = delay
    }

    nonisolated func accept(bytes: [UInt8]) -> any Request {
        AsyncRequest {
            await self.append(bytes)
        }
    }

    private func append(_ new: [UInt8]) async {
        if let delay {
            try? await Task.sleep(for: delay)
        }
        bytes += new
    }
}

/// Waits for connections of a server
final class Accepted: Sendable {

    private let stream: AsyncStream<TcpConnection>

    private let continuation: AsyncStream<TcpConnection>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream(of: TcpConnection.self)
    }

    func add(_ connection: TcpConnection) {
        continuation.yield(connection)
    }

    func next() async -> TcpConnection? {
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    }
}

/// A started server on a free port
func startServer() async throws -> (server: TcpServer, port: UInt16, accepted: Accepted) {
    let server = TcpServer(port: 0, host: "127.0.0.1")
    let accepted = Accepted()
    await server.onNewConnection { accepted.add($0) }
    try #require(await server.start())
    let port = try #require(await server.boundPort)
    return (server, port, accepted)
}

/// A connected pair of client and server connections
func connectedPair() async throws -> (server: TcpServer, client: any StreamConnection, remote: TcpConnection) {
    let (server, port, accepted) = try await startServer()
    let client = try #require(await TcpClient(host: "127.0.0.1", port: port).connect())
    let remote = try #require(await accepted.next())
    return (server, client, remote)
}

/// Wait until a condition is fulfilled, or fail after a timeout
func eventually(timeout: Duration = .seconds(10), _ condition: () async -> Bool) async -> Bool {
    let end = ContinuousClock.now + timeout
    while ContinuousClock.now < end {
        if await condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// A flag set by a close handler
actor CloseCounter {

    private(set) var count = 0

    func increment() {
        count += 1
    }

    nonisolated var handler: @Sendable () -> Void {
        { Task { await self.increment() } }
    }
}

func testData(_ count: Int, seed: Int = 0) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: ($0 &+ seed) &* 31 &+ ($0 >> 8)) }
}
