import Foundation

/**
 Process data from a remote component that transmits data

 Each received data message is forwarded to the receiver.
 Data messages with an `id` are responses to requests, which are not sent by this component, so they are dropped.
 */
public actor RemoteTransmitter {

    /// The connection to receive messages
    public let connection: any MessageConnection

    /// The object forwarding received data to the receiver
    private let forwarder: RemoteDataForwarder

    /**
     Create an interface to a remote transmitter.
     - Parameter receiver: The receiver to get data from the remote
     - Parameter connection: The connection to the component via a transport layer.
     */
    public init(receiver: any Receiver, connection: any MessageConnection) async {
        self.connection = connection
        self.forwarder = .init(receiver: receiver)

        // Register to receive messages from the component
        await connection.setReceiver(forwarder).wait()
    }
}

extension RemoteTransmitter: Distributor {

    /**
     Set the receiver for data received over the connection.
     - Parameter receiver: The receiver of the data coming in over this connection.
     */
    @discardableResult
    public nonisolated func setReceiver(_ receiver: (any Receiver)?) -> any Request {
        forwarder.setReceiver(receiver)
    }

    /**
     Get the receiver of incoming messages of this connection.
     */
    public func getReceiver() async -> (any Receiver)? {
        await forwarder.getReceiver()
    }
}
