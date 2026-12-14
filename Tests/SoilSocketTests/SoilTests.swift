import Foundation
import Testing
import Soil
import SoilSocket

@Suite("SOIL components", .timeLimit(.minutes(1)))
struct SoilTests {

    @Test("A remote storage returns the data of the host", arguments: [0, 1, 2])
    func remoteStorage(encodingIndex: Int) async throws {
        let encoding: any MessageEncoding = [
            JsonMessageEncoding(), CompactJsonMessageEncoding(), BinaryMessageEncoding()
        ][encodingIndex]
        let (server, client, remote) = try await connectedPair()

        let host = await remote.apply(framing: SyncByteLengthFraming(), encoding: encoding)
        let storage = InMemoryStorage()
        let hosted = await HostedStorage(hosting: storage, through: host)

        let connection = await client.apply(framing: SyncByteLengthFraming(), encoding: encoding)
        let remoteStorage = await RemoteStorage(connection: connection)

        let path: Path = ["some", "path"]
        await storage.accept(.integer(123), for: path, at: .current()).wait()
        let sample = await remoteStorage.currentSample(for: path)
        #expect(sample?.value == .integer(123))

        await remoteStorage.accept(.integer(456), for: ["other"], at: .current()).wait()
        #expect(await eventually { await storage.currentValue(for: ["other"]) == .integer(456) })

        _ = hosted
        await server.stop()
    }
}
