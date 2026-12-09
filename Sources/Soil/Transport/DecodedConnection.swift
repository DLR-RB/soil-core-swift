import Foundation

/**
 Apply an encoding to a binary connection to create a message-based connection.
 */
public actor DecodedConnection {

    /// The encoding to use for the messages
    private let encoding: any MessageEncoding

    /// The binary connection over which frames are exchanged
    private let connection: any FrameConnection

    /// The receiver getting decoded messages
    private weak var receiver: (any MessageReceiver)?

    /// The messages received before the first receiver was set
    private var pending: ReceiverBuffer<Message>

    private var log: Logger?

    /**
     Wrap a binary connection with an encoding.
     - Parameter connection: The binary connection to apply the encoding to
     - Parameter encoding: The encoding used for the binary connection.
     - Parameter logger: The logger for decoding errors
     - Parameter pendingMessageLimit: The maximum number of messages buffered until the first receiver is set.
     Further messages are dropped. Set to `0` to disable buffering.
     */
    public init(wrapping connection: any FrameConnection, encoding: any MessageEncoding, logger: Logger? = nil, pendingMessageLimit: Int = 100) async {
        self.connection = connection
        self.encoding = encoding
        self.log = logger
        self.pending = ReceiverBuffer(limit: pendingMessageLimit)

        await connection.setReceiver(self).wait()
    }

    /**
     Process binary messages received over the connection.

     Attempts to decode the message contained in the data and forwards it to the message connection.
     */
    private func didReceive(frame data: Data) async {
        // Attempt to decode the message from the data
        let message: Message
        do {
            message = try encoding.decode(data)
        } catch {
            log?.error("Failed to decode message: \(error)")
            return
        }

        // Forward the decoded message to the component connection
        await deliver(message)
    }

    /**
     Forward a message to the receiver, or buffer it until the first receiver is set.
     */
    private func deliver(_ message: Message) async {
        if pending.isBuffering {
            if !pending.append(message), pending.droppedCount == 1 {
                log?.warning("No receiver set and buffer full, dropping messages")
            }
            return
        }
        guard let receiver else {
            log?.warning("No receiver for message")
            return
        }
        await receiver.accept(message: message).wait()
    }

    /**
     Deliver the messages received before the first receiver was set.

     Messages arriving during delivery are buffered as well, so that all messages are delivered in order.
     */
    private func deliverPendingMessages() async {
        if pending.droppedCount > 0 {
            log?.warning("Dropped \(pending.droppedCount) messages received before the receiver was set")
        }
        while let message = pending.next() {
            guard let receiver else {
                // Receiver was removed during delivery
                pending.discardAll()
                return
            }
            await receiver.accept(message: message).wait()
        }
    }

    /**
     Send a message (actor-isolated) over the connection.

     Attempts to encode the message using the encoding layer, and forwards it over the data connection.
     - Parameter message: The message to transmit
     */
    private func send(_ message: Message) async {
        let data: Data
        do {
            data = try encoding.encode(message)
        } catch {
            log?.error("Failed to encode message: \(error)")
            return
        }
        await connection.send(message: data).wait()
    }
}

extension DecodedConnection: FrameReceiver {

    /**
     Process binary messages received over the connection.

     Attempts to decode the message contained in the data and forwards it to the message connection.
     */
    @discardableResult
    public nonisolated func accept(frame data: Data) -> any Request {
        AsyncRequest {
            await self.didReceive(frame: data)
        }
    }
}

extension DecodedConnection: MessageConnection {

    /**
     Send a message to the component via the underlying transport layer.
     - Parameter message: The message to send
     - Returns: The transmission request, which can be awaited to wait for transmission.
     - Note: The returned request does not wait for message delivery, only transmission.
     */
    @discardableResult
    public nonisolated func send(message: Message) -> any Request {
        AsyncRequest {
            await self.send(message)
        }
    }
}

extension DecodedConnection: MessageDistributor {

    /**
     Set the receiver for messages produced by this connection.

     Messages received before the first receiver is set are buffered (up to a limit),
     and delivered to the first receiver.
     - Parameter receiver: The receiver of the messages coming in over this connection.
     - Returns: A request which completes once the receiver is set, and any buffered messages are delivered.
     */
    @discardableResult
    public nonisolated func setReceiver(_ receiver: (any MessageReceiver)?) -> any Request {
        AsyncRequest {
            await self.set(receiver: receiver)
        }
    }

    private func set(receiver: (any MessageReceiver)?) async {
        self.receiver = receiver
        guard receiver != nil, pending.beginDelivery() else {
            return
        }
        await deliverPendingMessages()
    }

    public func getReceiver() async -> (any MessageReceiver)? {
        receiver
    }
}

extension DecodedConnection: Connection {

    public func isOpen() async -> Bool {
        await connection.isOpen()
    }

    @discardableResult
    public nonisolated func close() -> any Request {
        connection.close()
    }

    public func onClose(perform block: @escaping @Sendable () -> Void) async {
        await connection.onClose(perform: block)
    }
}
