import Foundation
import Testing
import Soil
import SoilSocket

@Suite("Server and client", .timeLimit(.minutes(1)))
struct ServerTests {

    @Test("Multiple clients")
    func multipleClients() async throws {
        let (server, port, accepted) = try await startServer()
        var clients: [(any StreamConnection, ByteCollector)] = []
        var remotes: [TcpConnection] = []
        for index in 0..<20 {
            let client = try #require(await TcpClient(host: "127.0.0.1", port: port).connect())
            let received = ByteCollector()
            await client.setReceiver(received).wait()
            clients.append((client, received))
            let remote = try #require(await accepted.next())
            await remote.send(bytes: [UInt8(index)]).wait()
            remotes.append(remote)
        }
        for (index, client) in clients.enumerated() {
            #expect(await eventually { await client.1.bytes == [UInt8(index)] })
        }
        await server.stop()
        for client in clients {
            #expect(await eventually { await !client.0.isOpen() })
        }
    }

    @Test("A host name can be used")
    func hostName() async throws {
        let (server, port, _) = try await startServer()
        let client = await TcpClient(host: "localhost", port: port).connect()
        #expect(client != nil)
        await server.stop()
    }

    @Test("A stopped server can be restarted on the same port")
    func restart() async throws {
        let (first, port, accepted) = try await startServer()
        let client = try #require(await TcpClient(host: "127.0.0.1", port: port).connect())
        _ = try #require(await accepted.next())
        await first.stop()
        await first.stop()
        #expect(await first.boundPort == nil)
        #expect(await eventually { await !client.isOpen() })
        #expect(await TcpClient(host: "127.0.0.1", port: port).connect() == nil)

        let second = TcpServer(port: port, host: "127.0.0.1")
        #expect(await second.start())
        #expect(await second.start())
        #expect(await second.boundPort == port)
        await second.stop()
    }

    @Test("Starting on an occupied port fails")
    func occupiedPort() async throws {
        let (first, port, _) = try await startServer()
        let second = TcpServer(port: port, host: "127.0.0.1")
        #expect(await !second.start())
        await first.stop()
    }

    @Test("Releasing a server frees the port")
    func releaseServer() async throws {
        var server: TcpServer? = TcpServer(port: 0, host: "127.0.0.1")
        #expect(await server?.start() == true)
        let port = try #require(await server?.boundPort)
        server = nil
        #expect(await eventually { await TcpClient(host: "127.0.0.1", port: port).connect() == nil })
    }

    @Test("Connecting to an unknown host fails")
    func unknownHost() async throws {
        #expect(await TcpClient(host: "host.invalid", port: 1).connect() == nil)
    }
}
