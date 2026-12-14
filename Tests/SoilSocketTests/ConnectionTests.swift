import Foundation
import Testing
import Soil
import SoilSocket

@Suite("Connection", .timeLimit(.minutes(1)))
struct ConnectionTests {

    @Test("Data is transmitted in both directions")
    func bothDirections() async throws {
        let (server, client, remote) = try await connectedPair()
        let clientData = ByteCollector()
        let serverData = ByteCollector()
        await client.setReceiver(clientData).wait()
        await remote.setReceiver(serverData).wait()

        await client.send(bytes: [1, 2, 3]).wait()
        await remote.send(bytes: [4, 5]).wait()

        #expect(await eventually { await serverData.bytes == [1, 2, 3] })
        #expect(await eventually { await clientData.bytes == [4, 5] })
        await server.stop()
    }

    @Test("Large data keeps its order, even without awaiting requests")
    func ordering() async throws {
        let (server, client, remote) = try await connectedPair()
        let received = ByteCollector()
        await remote.setReceiver(received).wait()

        let chunks = (0..<500).map { testData(10_000, seed: $0) }
        let requests = chunks.map { client.send(bytes: $0) }
        for request in requests {
            await request.wait()
        }

        let expected = chunks.flatMap { $0 }
        #expect(await eventually { await received.bytes.count == expected.count })
        #expect(await received.bytes == expected)
        await server.stop()
    }

    @Test("Data received before the receiver is set is delivered")
    func lateReceiver() async throws {
        let (server, client, remote) = try await connectedPair()
        // More than is buffered before reading pauses
        let data = testData(5_000_000)
        let request = client.send(bytes: data)
        try await Task.sleep(for: .milliseconds(200))

        let received = ByteCollector()
        await remote.setReceiver(received).wait()
        await request.wait()

        #expect(await eventually { await received.bytes.count == data.count })
        #expect(await received.bytes == data)
        await server.stop()
    }

    @Test("A slow receiver gets all data in order")
    func slowReceiver() async throws {
        let (server, client, remote) = try await connectedPair()
        let received = ByteCollector(delay: .milliseconds(1))
        await remote.setReceiver(received).wait()
        let data = testData(1_000_000)
        await client.send(bytes: data).wait()

        #expect(await eventually(timeout: .seconds(30)) { await received.bytes.count == data.count })
        #expect(await received.bytes == data)
        await server.stop()
    }

    @Test("Closing sends pending data, and notifies both sides once", arguments: [true, false])
    func close(closeClient: Bool) async throws {
        let (server, client, remote) = try await connectedPair()
        let (first, second): (any StreamConnection, any StreamConnection) = closeClient ? (client, remote) : (remote, client)
        let received = ByteCollector()
        await second.setReceiver(received).wait()
        let firstClosed = CloseCounter()
        let secondClosed = CloseCounter()
        await first.onClose(perform: firstClosed.handler)
        await second.onClose(perform: secondClosed.handler)

        let data = testData(3_000_000)
        first.send(bytes: data)
        await first.close().wait()
        await first.close().wait()

        #expect(await !first.isOpen())
        #expect(await eventually { await secondClosed.count == 1 })
        #expect(await !second.isOpen())
        #expect(await received.bytes == data)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await firstClosed.count == 1)
        #expect(await secondClosed.count == 1)
        await server.stop()
    }

    @Test("Closing does not lose sent data while the remote is still sending")
    func closeWhileReceiving() async throws {
        for _ in 0..<10 {
            let (server, port, accepted) = try await startServer()
            let client = try #require(await TcpClient(host: "127.0.0.1", port: port).connect())
            var remote = await accepted.next()
            let received = ByteCollector(delay: .milliseconds(1))
            await client.setReceiver(received).wait()
            let ignored = ByteCollector()
            await remote?.setReceiver(ignored).wait()

            let flood = Task {
                while await client.isOpen() {
                    await client.send(bytes: testData(10_000)).wait()
                }
            }
            try await Task.sleep(for: .milliseconds(10))
            let data = testData(2_000_000)
            remote?.send(bytes: data)
            await remote?.close().wait()
            // Releases the socket
            remote = nil

            #expect(await eventually { await received.bytes.count == data.count })
            #expect(await received.bytes == data)
            await flood.value
            await server.stop()
        }
    }

    @Test("A close handler registered after closing is called")
    func lateCloseHandler() async throws {
        let (server, client, _) = try await connectedPair()
        await client.close().wait()
        let counter = CloseCounter()
        await client.onClose(perform: counter.handler)
        #expect(await eventually { await counter.count == 1 })
        await server.stop()
    }

    @Test("Releasing a connection closes it")
    func release() async throws {
        let (server, port, accepted) = try await startServer()
        var client = await TcpClient(host: "127.0.0.1", port: port).connect()
        try #require(client != nil)
        let remote = try #require(await accepted.next())
        client = nil
        #expect(await eventually { await !remote.isOpen() })
        await server.stop()
    }

    @Test("Closing is possible while the remote does not read", arguments: [true, false])
    func closeBlocked(await_: Bool) async throws {
        let (server, client, remote) = try await connectedPair()
        // Without receiver, the remote stops reading after some time
        let request = client.send(bytes: [UInt8](repeating: 1, count: 50_000_000))
        try await Task.sleep(for: .milliseconds(100))
        let closed = client.close()
        if await_ {
            await closed.wait()
            await request.wait()
            #expect(await !client.isOpen())
        }
        _ = remote
        await server.stop()
    }

    @Test("A receiver can close the connection")
    func closeFromReceiver() async throws {
        actor Closer: StreamReceiver {
            let connection: TcpConnection
            var done = false

            init(_ connection: TcpConnection) {
                self.connection = connection
            }

            nonisolated func accept(bytes: [UInt8]) -> any Request {
                AsyncRequest { await self.closeConnection() }
            }

            func closeConnection() async {
                await connection.close().wait()
                done = true
            }
        }
        let (server, client, remote) = try await connectedPair()
        let closer = Closer(remote)
        await remote.setReceiver(closer).wait()
        await client.send(bytes: [1]).wait()
        #expect(await eventually { await closer.done })
        #expect(await eventually { await !client.isOpen() })
        await server.stop()
    }
}
