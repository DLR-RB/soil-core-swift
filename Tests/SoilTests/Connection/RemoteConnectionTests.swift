import Foundation
import Testing
import Soil

@Suite("Remote transmitters and connections")
struct RemoteConnectionTests {

    @Test("Transmitter forwards data messages")
    func transmitter() async {
        let connection = RecordingMessageConnection()
        let receiver = CollectingReceiver()
        let transmitter = await RemoteTransmitter(receiver: receiver, connection: connection)
        #expect(await transmitter.getReceiver() as? CollectingReceiver === receiver)

        await connection.receive(.value(.integer(1), for: ["a"]))
        // Responses and other messages are dropped
        await connection.receive(.value(.integer(2), for: ["a"], inResponseTo: 1))
        await connection.receive(.request(["a"]))
        #expect(receiver.received.count == 1)
        #expect(receiver.received.first?.path == ["a"])

        // Changing the receiver
        let other = CollectingReceiver()
        await transmitter.setReceiver(other).wait()
        #expect(await transmitter.getReceiver() as? CollectingReceiver === other)
        await connection.receive(.value(.integer(3), for: ["b"]))
        #expect(receiver.received.count == 1)
        #expect(other.received.count == 1)

        // Removing the receiver
        await transmitter.setReceiver(nil).wait()
        #expect(await transmitter.getReceiver() == nil)
        await connection.receive(.value(.integer(4), for: ["b"]))
        #expect(other.received.count == 1)
    }

    @Test("Connection forwards data in both directions")
    func connection() async {
        let connection = RecordingMessageConnection()
        let receiver = CollectingReceiver()
        let remote = await RemoteConnection(receiver: receiver, connection: connection)
        #expect(await remote.getReceiver() as? CollectingReceiver === receiver)

        // Incoming data
        await connection.receive(.value(.integer(1), for: ["a"]))
        await connection.receive(.value(.integer(2), for: ["a"], inResponseTo: 1))
        #expect(receiver.received.count == 1)

        // Outgoing data
        await remote.accept(SampleTree(value: .integer(3)), for: ["b"]).wait()
        let sent = await connection.sentMessages
        #expect(sent.count == 1)
        #expect(sent.first?.type == .data)
        #expect(sent.first?.path == ["b"])
        #expect(sent.first?.data.currentValue == .integer(3))

        let other = CollectingReceiver()
        await remote.setReceiver(other).wait()
        #expect(await remote.getReceiver() as? CollectingReceiver === other)
    }
}
