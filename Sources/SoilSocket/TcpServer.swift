import Foundation
import Soil

/**
 A TCP socket server.

 The server keeps all accepted connections until they are closed, or the server is stopped.
 */
public actor TcpServer {

    /// The address of the interface to listen on
    private let host: String

    /// The port where the socket is opened
    private let port: UInt16

    /// The logger to send events to.
    private var log: (any Logger)?

    /// Called whenever a new client connects
    private var onNewConnection: (@Sendable (TcpConnection) -> Void)?

    /// The currently open server socket
    private var listener: Listener?

    /// Completes once the previous server socket is closed
    private var stopping: (any Request)?

    private var connections: [ObjectIdentifier: TcpConnection] = [:]

    /**
     Create a TCP socket server.
     - Parameter port: The port where the socket should be opened, or `0` to use any free port (see `boundPort`)
     - Parameter host: The address of the interface to listen on. The default accepts IPv4 connections on all interfaces.
     - Parameter logger: The logger to receive server events.
     */
    public init(port: UInt16, host: String = "0.0.0.0", logger: (any Logger)? = nil) {
        self.port = port
        self.host = host
        self.log = logger
    }

    deinit {
        listener?.stop()
        for connection in connections.values {
            connection.close()
        }
    }

    /// The port of the open server socket, or `nil` if the server is not running
    public var boundPort: UInt16? {
        listener?.port
    }

    /**
     Add a logger to receive information about server events.
     - Parameter logger: The logger to receive the events (`nil` disables logging)
     */
    public func setLogger(_ logger: (any Logger)?) {
        self.log = logger
    }

    /**
     Register a callback to receive new connections.

     Register the callback before starting the server, since connections are closed while no callback exists.
     - Parameter callback: The closure to call when a new client connects
     */
    public func onNewConnection(perform callback: (@Sendable (TcpConnection) -> Void)?) {
        self.onNewConnection = callback
    }

    /**
     Open the server socket. A running server is stopped first.
     - Returns: `true`, if the server was started
     */
    public func start() async -> Bool {
        await stop()
        // Another call may have started the server in the meantime
        guard listener == nil else {
            return true
        }
        log?.info("Starting server on port \(port)")
        let socket: SystemSocket
        do {
            socket = try SystemSocket.listening(host: host, port: port)
        } catch {
            log?.error("Failed to start server on port \(port): \(error)")
            return false
        }
        let listener = Listener(port: socket.localPort)
        self.listener = listener
        listener.start(socket: socket, for: self)
        log?.info("Listening on port \(listener.port ?? port)")
        return true
    }

    /**
     Close the server socket and all connections.
     */
    public func stop() async {
        if let listener {
            log?.info("Stopping server...")
            self.listener = nil
            listener.stop()
            let closed = listener.closed
            stopping = AsyncRequest {
                for await _ in closed { }
            }
        }
        let open = connections.values
        connections = [:]
        // Close all at once, since each one may wait for pending data to be sent
        let closing = open.map { $0.close() }
        for request in closing {
            await request.wait()
        }
        await stopping?.wait()
    }

    fileprivate func didAccept(_ socket: SystemSocket, from source: Listener) async {
        guard source === listener else {
            return
        }
        log?.info("Client connected")
        let connection = TcpConnection(socket: socket)
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        await connection.onClose { [weak self] in
            Task {
                await self?.remove(id)
            }
        }
        // The server may have been stopped while suspended
        guard source === listener else {
            connection.close()
            return
        }
        guard let onNewConnection else {
            log?.warning("No callback for new connections, closing connection")
            connection.close()
            return
        }
        onNewConnection(connection)
        connection.startReceiving()
    }

    private func remove(_ id: ObjectIdentifier) {
        connections[id] = nil
    }

    fileprivate func listenerFailed(_ error: SocketError) {
        log?.error("\(error)")
    }
}

/**
 The thread accepting clients of a server socket.

 The thread owns the socket, and closes it before `closed` finishes.
 */
private final class Listener: Sendable {

    /// The port of the server socket
    let port: UInt16?

    /// Finishes once the thread has ended and closed the socket
    let closed: AsyncStream<Void>

    private let completion: AsyncStream<Void>.Continuation

    private let stopped = Flag()

    init(port: UInt16?) {
        self.port = port
        (closed, completion) = AsyncStream.makeStream(of: Void.self)
    }

    func stop() {
        stopped.set()
    }

    func start(socket: SystemSocket, for server: TcpServer) {
        let owner = Owner(socket)
        let stopped = self.stopped
        let completion = self.completion
        // The thread must not keep the server alive
        let thread = Thread { [weak self, weak server] in
            while !stopped.isSet, server != nil, let socket = owner.socket {
                guard socket.waitUntilReady(forWriting: false) else {
                    continue
                }
                do {
                    guard let client = try socket.acceptClient() else {
                        continue
                    }
                    guard let server, let self else {
                        break
                    }
                    blockingWait { await server.didAccept(client, from: self) }
                } catch {
                    // E.g. too many open files, which may resolve later
                    if let server, let error = error as? SocketError {
                        blockingWait { await server.listenerFailed(error) }
                    }
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }
            owner.socket = nil
            completion.finish()
        }
        thread.name = "SoilSocket.accept"
        thread.start()
    }

    /// Holds the socket, so that it can be released by the thread using it
    private final class Owner: @unchecked Sendable {

        var socket: SystemSocket?

        init(_ socket: SystemSocket) {
            self.socket = socket
        }
    }
}
