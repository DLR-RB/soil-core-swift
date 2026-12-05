import Foundation

/**
 Forward data messages received from a remote component to a receiver.

 Each data message is processed independently, and its data is forwarded immediately.
 Data messages with an `id` are responses to requests, but no requests are sent through the forwarder.
 They are therefore dropped, as required for responses that don't belong to an outstanding request.
 */
actor RemoteDataForwarder {

    /// The receiver injesting updates from the remote component
    private var receiver: (any Receiver)?

    /**
     Create a handler to forward messages.
     - Parameter receiver: The receiver of the data
     */
    init(receiver: (any Receiver)?) {
        self.receiver = receiver
    }
}

extension RemoteDataForwarder: Distributor {

    /**
     Set the receiver for data received over the connection.
     - Parameter receiver: The receiver of the data coming in over this connection.
     */
    @discardableResult
    public nonisolated func setReceiver(_ receiver: (any Receiver)?) -> any Request {
        AsyncRequest {
            await self.set(receiver: receiver)
        }
    }

    private func set(receiver: (any Receiver)?) {
        self.receiver = receiver
    }

    /**
     Get the receiver of incoming messages of this connection.
     */
    public func getReceiver() -> (any Receiver)? {
        return receiver
    }
}

extension RemoteDataForwarder: MessageReceiver {

    /**
     Process a received data message, and forward its data to the receiver.
     - Parameter message: The received data message
     */
    @discardableResult
    public nonisolated func accept(message: Message) -> any Request {
        AsyncRequest {
            await self.didReceive(message: message)
        }
    }

    private func didReceive(message: Message) async {
        guard message.type == .data else {
            // Not a data message, so we ignore it
            return
        }
        guard message.id == nil else {
            // A response to a request that was not sent by this component
            return
        }
        await receiver?.accept(message.data, for: message.path).wait()
    }
}
