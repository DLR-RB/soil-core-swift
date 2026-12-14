import Testing
import Foundation
import Soil

@Suite("RemoteObservableStorage")
struct RemoteObservableStorageTests {

    @Test("Sets the receiver of the connection only once")
    func testSingleReceiverAssignment() async {
        let connection = HoldingMessageConnection()
        let remote = await RemoteObservableStorage(connection: connection)

        #expect(await connection.receiverAssignments == 1)
        #expect(await connection.getReceiver() as? RemoteObservableStorage === remote)
    }

    @Test("Doesn't forward responses to the subscription receiver")
    func testResponsesAreNotSubscriptionUpdates() async {
        let connection = HoldingMessageConnection()
        let remote = await RemoteObservableStorage(connection: connection)
        let receiver = InMemoryStorage()
        await remote.setReceiver(receiver).wait()
        await remote.include([], depth: nil).wait()

        // A response to a request (with an id) is not an update
        await connection.receive(.value(.integer(1), for: ["a"], inResponseTo: 1, withCount: 1))
        // A message without an id is an update
        await connection.receive(.value(.integer(2), for: ["b"]))

        #expect(await receiver.currentValue(for: ["a"]) == nil)
        #expect(await receiver.currentValue(for: ["b"]) == .integer(2))
    }
}
