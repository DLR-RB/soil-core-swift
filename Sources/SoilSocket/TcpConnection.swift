import Foundation
import Soil

/**
 A TCP socket connection.

 Received bytes are passed to the receiver in order, and the next bytes are only read after
 the receiver has processed the previous ones, so that slow receivers slow down the sender.
 Bytes arriving before the first receiver is set are buffered and delivered to it.

 The receiver is referenced weakly. The connection is closed when it is deallocated.
 */
public actor TcpConnection: StreamConnection {

    /// The default number of bytes read from the socket at once
    public static let defaultBufferSize = 65_536

    /// The number of bytes buffered until the first receiver is set, before reading pauses
    private static let pendingLimit = 1_048_576

    /// The time to wait for pending data to be sent when closing the connection
    private static let flushTimeout: TimeInterval = 5

    /// The time to wait for the remote to close its side of a closed connection
    private static let lingerTimeout: TimeInterval = 1

    private let socket: SystemSocket

    /// Executes the send operations one after another, in the order of the calls
    private let sendQueue = DispatchQueue(label: "SoilSocket.send")

    /// Indicates that `close()` was called
    private let closing = Flag()

    private weak var receiver: (any StreamReceiver)?

    private var hadReceiver = false

    private var isDeliveringPending = false

    private var pending: [[UInt8]] = []

    private var pendingCount = 0

    private var closeHandlers: [@Sendable () -> Void] = []

    private var isClosed = false

    private var log: (any Logger)?

    private var didWarnAboutMissingReceiver = false

    init(socket: SystemSocket, receiver: (any StreamReceiver)? = nil, logger: (any Logger)? = nil) {
        self.socket = socket
        self.receiver = receiver
        self.hadReceiver = receiver != nil
        self.log = logger
    }

    deinit {
        socket.shutDown()
        if !isClosed {
            closeHandlers.forEach { $0() }
        }
    }

    /**
     Set the logger for events of the connection.
     - Parameter logger: The logger to receive the events (`nil` disables logging)
     */
    public func set(logger: (any Logger)?) {
        self.log = logger
    }

    // MARK: Distributor

    @discardableResult
    public nonisolated func setReceiver(_ receiver: (any StreamReceiver)?) -> any Request {
        AsyncRequest {
            await self.set(receiver: receiver)
        }
    }

    public func getReceiver() -> (any StreamReceiver)? {
        receiver
    }

    private func set(receiver: (any StreamReceiver)?) async {
        self.receiver = receiver
        didWarnAboutMissingReceiver = false
        guard receiver != nil, !hadReceiver else {
            return
        }
        hadReceiver = true

        // Bytes arriving during delivery are appended to the buffer, to keep the order
        isDeliveringPending = true
        while !pending.isEmpty, let current = self.receiver {
            let bytes = pending.removeFirst()
            await current.accept(bytes: bytes).wait()
        }
        pending = []
        pendingCount = 0
        isDeliveringPending = false
    }

    // MARK: Sending

    /**
     Send bytes over the connection.

     The bytes are sent in the order of the calls, even if the requests are not awaited.
     - Parameter bytes: The bytes to send
     - Returns: A request which completes once the bytes are handed to the system, or sending failed.
     */
    @discardableResult
    public nonisolated func send(bytes: [UInt8]) -> any Request {
        guard !closing.isSet else {
            return AsyncRequest {
                await self.log?.debug("Connection closed, not sending \(bytes.count) bytes")
            }
        }
        let (result, completion) = AsyncStream.makeStream(of: SocketError?.self)
        // Enqueue synchronously to preserve the call order
        sendQueue.async { [socket] in
            do {
                try socket.sendAll(bytes)
                completion.yield(nil)
            } catch {
                // A partially sent message corrupts the stream, so the connection can't be used anymore
                socket.shutDown()
                completion.yield(error as? SocketError)
            }
            completion.finish()
        }
        return AsyncRequest {
            for await error in result {
                await self.didSend(count: bytes.count, error: error)
            }
        }
    }

    private func didSend(count: Int, error: SocketError?) {
        if let error {
            log?.error("\(error)")
            didClose()
        } else {
            log?.debug("\(count) bytes sent")
        }
    }

    // MARK: Receiving

    /// Start the thread which reads from the socket. Must be called exactly once.
    nonisolated func startReceiving(bufferSize: Int = TcpConnection.defaultBufferSize) {
        let socket = self.socket
        // The thread must not keep the connection alive
        let thread = Thread { [weak self] in
            var buffer = [UInt8](repeating: 0, count: max(1, bufferSize))
            var failure: SocketError?

            reading: while !socket.isShutDown {
                guard socket.waitUntilReady(forWriting: false) else {
                    if self == nil { break }
                    continue
                }
                switch socket.receive(into: &buffer) {
                case .wouldBlock:
                    continue
                case .endOfStream:
                    break reading
                case .failure(let error):
                    failure = error
                    break reading
                case .data(let count):
                    let bytes = Array(buffer[0..<count])
                    // Retry while the buffer for a missing receiver is full
                    while !socket.isShutDown {
                        guard let connection = self else { return }
                        if blockingWait({ await connection.deliver(bytes) }) {
                            break
                        }
                        Thread.sleep(forTimeInterval: 0.01)
                    }
                }
            }

            // A local close is handled by `close()`
            if socket.isShutDown {
                Self.discardRemaining(of: socket, using: &buffer)
                return
            }
            guard let connection = self else {
                return
            }
            socket.shutDown()
            let error = failure
            blockingWait { await connection.didEndReceiving(error: error) }
        }
        thread.name = "SoilSocket.receive"
        thread.start()
    }

    /**
     Read until the remote also closes the connection, so that it receives all data sent before.
     */
    private static func discardRemaining(of socket: SystemSocket, using buffer: inout [UInt8]) {
        let deadline = Date().addingTimeInterval(lingerTimeout)
        while Date() < deadline {
            guard socket.waitUntilReady(forWriting: false) else {
                continue
            }
            switch socket.receive(into: &buffer) {
            case .data, .wouldBlock:
                continue
            case .endOfStream, .failure:
                return
            }
        }
    }

    /**
     Pass received bytes to the receiver, or buffer them until the first receiver is set.
     - Returns: `false`, if the buffer is full
     */
    private func deliver(_ bytes: [UInt8]) async -> Bool {
        if !hadReceiver || isDeliveringPending {
            guard pendingCount < Self.pendingLimit else {
                return false
            }
            pending.append(bytes)
            pendingCount += bytes.count
            return true
        }

        log?.debug("\(bytes.count) bytes received")
        if let receiver {
            await receiver.accept(bytes: bytes).wait()
        } else if !didWarnAboutMissingReceiver {
            log?.warning("No receiver for received bytes")
            didWarnAboutMissingReceiver = true
        }
        return true
    }

    private func didEndReceiving(error: SocketError?) {
        if let error {
            log?.error("\(error)")
        } else {
            log?.debug("Connection closed by remote")
        }
        didClose()
    }

    private func didClose() {
        guard !isClosed else {
            return
        }
        isClosed = true
        log?.info("Closed")
        let handlers = closeHandlers
        closeHandlers = []
        handlers.forEach { $0() }
    }
}

// MARK: Connection

extension TcpConnection: Connection {

    /// Indicate if the connection is open and can receive and transmit data
    public func isOpen() -> Bool {
        !isClosed && !closing.isSet && !socket.isShutDown
    }

    /**
     Close the connection, after sending all data passed to `send(bytes:)` before.
     - Returns: A request which completes once the connection is closed.
     */
    @discardableResult
    public nonisolated func close() -> any Request {
        closing.set()
        let (flushed, completion) = AsyncStream.makeStream(of: Void.self)
        sendQueue.async { [socket] in
            socket.shutDown()
            completion.finish()
        }
        // Don't wait forever for a remote which does not read the data
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.flushTimeout) { [weak socket] in
            socket?.shutDown()
        }
        return AsyncRequest {
            for await _ in flushed { }
            await self.didClose()
        }
    }

    /**
     Execute a closure when the connection is closed.

     All registered closures are executed once. A closure registered after closing is executed immediately.
     - Parameter block: The closure to execute
     */
    public func onClose(perform block: @escaping @Sendable () -> Void) {
        guard !isClosed else {
            block()
            return
        }
        closeHandlers.append(block)
    }
}

/// A thread safe flag which can only be set
final class Flag: @unchecked Sendable {

    private let lock = NSLock()

    private var value = false

    var isSet: Bool {
        lock.withLock { value }
    }

    func set() {
        lock.withLock { value = true }
    }
}
