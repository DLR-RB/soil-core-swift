
/**
 A message connection that prints all incoming and outgoing messages
 */
public actor PrintingMessageConnection: MessageConnection {

    private let connection: any MessageConnection

    private weak var receiver: (any MessageReceiver)?

    /// The messages received before the first receiver was set
    private var pending: ReceiverBuffer<Message>

    /**
     Wrap a connection to print all messages.
     - Parameter connection: The connection to print the messages of
     - Parameter pendingMessageLimit: The maximum number of incoming messages buffered until the first receiver is set.
     Further messages are dropped. Set to `0` to disable buffering.
     */
    public init(connection: any MessageConnection, pendingMessageLimit: Int = 100) async {
        self.connection = connection
        self.pending = ReceiverBuffer(limit: pendingMessageLimit)
        await connection.setReceiver(self).wait()
    }

    public nonisolated func send(message: Message) -> any Request {
        print("Out: \(message)")
        return connection.send(message: message)
    }
}

extension PrintingMessageConnection: Connection {

    public func isOpen() async -> Bool {
        await connection.isOpen()
    }

    public nonisolated func close() -> any Request {
        connection.close()
    }

    public func onClose(perform block: @escaping @Sendable () -> Void) async {
        await connection.onClose(perform: block)
    }
}

extension PrintingMessageConnection: MessageDistributor {

    /**
     Set the receiver for messages coming in over this connection.

     Messages received before the first receiver is set are buffered (up to a limit),
     and delivered to the first receiver.
     - Parameter receiver: The receiver of incoming messages.
     - Returns: A request which completes once the receiver is set, and any buffered messages are delivered.
     */
    public nonisolated func setReceiver(_ receiver: (any MessageReceiver)?) -> any Request {
        AsyncRequest {
            await self.setReceiverInternal(receiver)
        }
    }

    private func setReceiverInternal(_ receiver: (any MessageReceiver)?) async {
        self.receiver = receiver
        guard receiver != nil, pending.beginDelivery() else {
            return
        }
        await deliverPendingMessages()
    }

    public func getReceiver() async -> (any MessageReceiver)? {
        return self.receiver
    }
}

extension PrintingMessageConnection: MessageReceiver {

    public nonisolated func accept(message: Message) -> any Request {
        AsyncRequest {
            await self.acceptInternal(message: message)
        }
    }

    private func acceptInternal(message: Message) async {
        print("In: \(message)")
        if pending.isBuffering {
            if !pending.append(message) {
                print("Dropped (no receiver): \(message)")
            }
            return
        }
        guard let receiver else {
            return
        }
        await receiver.accept(message: message).wait()
    }

    /**
     Deliver the messages received before the first receiver was set.

     Messages arriving during delivery are buffered as well, so that all messages are delivered in order.
     */
    private func deliverPendingMessages() async {
        while let message = pending.next() {
            guard let receiver else {
                // Receiver was removed during delivery
                pending.discardAll()
                return
            }
            await receiver.accept(message: message).wait()
        }
    }
}
