import Foundation
import Soil

/**
 A test connection that holds all received messages until the first receiver is set.

 The held messages are delivered to the first receiver that is set,
 similar to connections that buffer messages during a handshake.
 Messages sent over the connection are recorded.
 */
actor HoldingMessageConnection: MessageConnection {

    /// The messages sent over the connection, in order
    private(set) var sentMessages: [Message] = []

    /// The messages received before a receiver was set
    private var heldMessages: [Message] = []

    /// The receiver of incoming messages
    private var receiver: (any MessageReceiver)?

    /// The number of times a non-nil receiver was set
    private(set) var receiverAssignments = 0

    init() { }

    private func record(_ message: Message) {
        sentMessages.append(message)
    }

    @discardableResult
    nonisolated func send(message: Message) -> any Request {
        AsyncRequest {
            await self.record(message)
        }
    }

    /**
     Simulate receiving a message from the remote.

     If no receiver is set, the message is held until a receiver is set.
     Otherwise this function waits until the receiver handled the message.
     */
    func receive(_ message: Message) async {
        guard let receiver else {
            heldMessages.append(message)
            return
        }
        await receiver.accept(message: message).wait()
    }

    @discardableResult
    nonisolated func setReceiver(_ receiver: (any MessageReceiver)?) -> any Request {
        AsyncRequest {
            await self.set(receiver: receiver)
        }
    }

    private func set(receiver: (any MessageReceiver)?) async {
        self.receiver = receiver
        guard let receiver else {
            return
        }
        receiverAssignments += 1
        // Release the held messages to the first receiver
        let messages = heldMessages
        heldMessages = []
        for message in messages {
            await receiver.accept(message: message).wait()
        }
    }

    func getReceiver() -> (any MessageReceiver)? {
        receiver
    }

    func isOpen() -> Bool {
        true
    }

    @discardableResult
    nonisolated func close() -> any Request {
        CompletedRequest()
    }

    func onClose(perform block: @escaping @Sendable () -> Void) {

    }
}
