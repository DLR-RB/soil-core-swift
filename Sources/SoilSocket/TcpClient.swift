import Foundation
import Soil

/**
 A TCP socket client
 */
public struct TcpClient: Sendable {

    /// The host name or IP address where the server socket is located
    public let host: String

    /// The port where the server socket is located
    public let port: UInt16

    /// The logger to receive client events.
    private let log: (any Logger)?

    /**
     Create a TCP socket client.
     - Parameter host: The host name or IP address where the server socket is located
     - Parameter port: The port where the server socket is located
     - Parameter logger: The logger to receive client events.
     */
    public init(host: String, port: UInt16, logger: (any Logger)? = nil) {
        self.host = host
        self.port = port
        self.log = logger
    }

    /**
     Connect to the server.
     - Parameter receiver: The processor of data received over the connection. It is referenced weakly.
     - Parameter logger: The logger to set for the connection
     - Parameter bufferSize: The maximum number of bytes read from the socket at once
     - Parameter timeout: The maximum time in seconds to wait for each address of the host
     - Returns: The stream, if the connection succeeds. The connection is closed when the stream is deallocated.
     */
    public func connect(
        receiver: (any StreamReceiver)? = nil,
        logger: (any Logger)? = nil,
        bufferSize: Int = TcpConnection.defaultBufferSize,
        timeout: TimeInterval = 10
    ) async -> (any StreamConnection)? {
        log?.info("Connecting to \(host):\(port)")
        let socket: SystemSocket
        do {
            socket = try await offload { [host, port] in
                try SystemSocket.connected(host: host, port: port, timeout: timeout)
            }
        } catch {
            log?.error("Failed to connect: \(error)")
            return nil
        }

        log?.info("Connected")
        let connection = TcpConnection(socket: socket, receiver: receiver, logger: logger)
        connection.startReceiving(bufferSize: bufferSize)
        return connection
    }
}
