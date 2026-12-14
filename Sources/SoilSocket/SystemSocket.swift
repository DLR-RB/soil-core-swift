/*
 The only file with platform specific code.

 It wraps the BSD socket API (Linux, Apple platforms) and WinSock (Windows) in a common interface,
 so that the connection, client and server implementations are identical on all platforms.

 All sockets are non-blocking. Waiting is done in short intervals, so that a `shutDown()` from
 another thread is noticed on all platforms.
 */

import Foundation

#if os(Windows)
import WinSDK
private typealias Descriptor = SOCKET
#else
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
private typealias Descriptor = Int32
#endif

/// An error of a socket operation
struct SocketError: Error, CustomStringConvertible, Sendable {

    /// The operation which failed
    let operation: String

    /// The system error message
    let reason: String

    var description: String {
        "\(operation) failed: \(reason)"
    }

    init(_ operation: String, reason: String) {
        self.operation = operation
        self.reason = reason
    }

    init(_ operation: String, code: Int32) {
        #if os(Windows)
        self.init(operation, reason: "WinSock error \(code)")
        #else
        self.init(operation, reason: "\(String(cString: strerror(code))) (\(code))")
        #endif
    }

    /// The error of the last failed call on the current thread
    static func last(_ operation: String) -> SocketError {
        SocketError(operation, code: lastErrorCode())
    }
}

private func lastErrorCode() -> Int32 {
    #if os(Windows)
    return WSAGetLastError()
    #else
    return errno
    #endif
}

/// Indicates that a non-blocking call could not be performed yet
private func isTemporary(_ code: Int32) -> Bool {
    #if os(Windows)
    return code == WSAEWOULDBLOCK || code == WSAEINTR
    #else
    return code == EAGAIN || code == EWOULDBLOCK || code == EINTR
    #endif
}

#if os(Windows)
/// WinSock must be initialized once before use. It stays initialized until the process exits.
private let winSockStartup: Int32 = {
    var data = WSAData()
    return WSAStartup(0x0202, &data)
}()
#endif

/**
 A non-blocking TCP socket.

 The descriptor is closed when the object is deallocated, so it can never be used after closing.
 Call `shutDown()` to end the communication while other threads still use the socket.
 */
final class SystemSocket: @unchecked Sendable {

    /// The result of a receive operation
    enum ReceiveResult {
        case data(Int)
        case wouldBlock
        case endOfStream
        case failure(SocketError)
    }

    /// The interval after which waiting operations check for a shutdown
    static let pollInterval: Int32 = 50

    private let descriptor: Descriptor

    private let lock = NSLock()

    private var _isShutDown = false

    /// Indicates that `shutDown()` was called
    var isShutDown: Bool {
        lock.withLock { _isShutDown }
    }

    private init(descriptor: Descriptor) {
        self.descriptor = descriptor
    }

    deinit {
        #if os(Windows)
        closesocket(descriptor)
        #else
        close(descriptor)
        #endif
    }

    // MARK: Creation

    /**
     Create a listening socket.
     - Parameter host: The address of the interface to listen on
     - Parameter port: The port, or `0` to use any free port
     - Parameter backlog: The maximum number of connections waiting to be accepted
     */
    static func listening(host: String, port: UInt16, backlog: Int32 = 256) throws -> SystemSocket {
        try withAddresses(host: host, port: port, passive: true) { address in
            let socket = try create(address)
            // Allow restarting a server while old connections are in TIME_WAIT.
            // Windows allows this by default, and `SO_REUSEADDR` would let others take over the port there.
            #if os(Windows)
            let length = Int32(address.ai_addrlen)
            #else
            socket.setOption(level: SOL_SOCKET, name: SO_REUSEADDR, value: 1)
            let length = socklen_t(address.ai_addrlen)
            #endif
            guard bind(socket.descriptor, address.ai_addr, length) == 0 else {
                throw SocketError.last("bind")
            }
            guard listen(socket.descriptor, backlog) == 0 else {
                throw SocketError.last("listen")
            }
            return socket
        }
    }

    /**
     Connect to a server. Blocks until the connection is established.
     - Parameter host: The host name or IP address of the server
     - Parameter port: The port of the server
     - Parameter timeout: The maximum time to wait for each address of the host
     */
    static func connected(host: String, port: UInt16, timeout: TimeInterval) throws -> SystemSocket {
        try withAddresses(host: host, port: port, passive: false) { address in
            let socket = try create(address)
            #if os(Windows)
            let result = WinSDK.connect(socket.descriptor, address.ai_addr, Int32(address.ai_addrlen))
            #else
            let result = connect(socket.descriptor, address.ai_addr, socklen_t(address.ai_addrlen))
            #endif
            if result != 0 {
                let code = lastErrorCode()
                #if os(Windows)
                let inProgress = code == WSAEWOULDBLOCK
                #else
                let inProgress = code == EINPROGRESS || code == EINTR
                #endif
                guard inProgress else {
                    throw SocketError("connect", code: code)
                }
                let deadline = Date().addingTimeInterval(timeout)
                while !socket.waitUntilReady(forWriting: true) {
                    guard Date() < deadline else {
                        throw SocketError("connect", reason: "Timeout after \(timeout) seconds")
                    }
                }
                let pending = socket.pendingError()
                guard pending == 0 else {
                    throw SocketError("connect", code: pending)
                }
            }
            socket.configureConnection()
            return socket
        }
    }

    /**
     Accept a waiting client.
     - Returns: The socket of the client, or `nil` if no client is waiting.
     */
    func acceptClient() throws -> SystemSocket? {
        let client = accept(descriptor, nil, nil)
        #if os(Windows)
        let failed = client == INVALID_SOCKET
        #else
        let failed = client < 0
        #endif
        if failed {
            let code = lastErrorCode()
            if isTemporary(code) {
                return nil
            }
            throw SocketError("accept", code: code)
        }
        let socket = SystemSocket(descriptor: client)
        try socket.makeNonBlocking()
        socket.configureConnection()
        return socket
    }

    // MARK: Data transfer

    /**
     Read the available bytes.
     - Parameter buffer: The buffer to write the received bytes to
     */
    func receive(into buffer: inout [UInt8]) -> ReceiveResult {
        let count = buffer.withUnsafeMutableBytes { pointer -> Int in
            #if os(Windows)
            return Int(recv(descriptor, pointer.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(pointer.count), 0))
            #else
            return Int(recv(descriptor, pointer.baseAddress!, pointer.count, 0))
            #endif
        }
        if count > 0 {
            return .data(count)
        }
        if count == 0 {
            return .endOfStream
        }
        let code = lastErrorCode()
        return isTemporary(code) ? .wouldBlock : .failure(SocketError("receive", code: code))
    }

    /**
     Send all bytes. Blocks until the bytes are handed to the system, or the socket is shut down.
     */
    func sendAll(_ bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { pointer in
            guard let base = pointer.baseAddress else {
                return
            }
            var offset = 0
            while offset < pointer.count {
                guard !isShutDown else {
                    throw SocketError("send", reason: "Connection closed")
                }
                #if os(Windows)
                let chunk = Int32(min(pointer.count - offset, Int(Int32.max)))
                let sent = Int(WinSDK.send(descriptor, (base + offset).assumingMemoryBound(to: CChar.self), chunk, 0))
                #elseif canImport(Darwin)
                // SIGPIPE is disabled with `SO_NOSIGPIPE`
                let sent = send(descriptor, base + offset, pointer.count - offset, 0)
                #else
                let sent = send(descriptor, base + offset, pointer.count - offset, Int32(MSG_NOSIGNAL))
                #endif
                if sent >= 0 {
                    offset += Int(sent)
                    continue
                }
                let code = lastErrorCode()
                guard isTemporary(code) else {
                    throw SocketError("send", code: code)
                }
                _ = waitUntilReady(forWriting: true)
            }
        }
    }

    /**
     Wait for at most `pollInterval` milliseconds until the socket can be read or written.
     - Returns: `true`, if the next operation will not block (which includes errors)
     */
    func waitUntilReady(forWriting: Bool) -> Bool {
        #if os(Windows)
        var set = fd_set()
        set.fd_count = 1
        set.fd_array.0 = descriptor
        var errors = set
        var timeout = timeval(tv_sec: 0, tv_usec: Self.pollInterval * 1000)
        let ready = forWriting
            ? select(0, nil, &set, &errors, &timeout)
            : select(0, &set, nil, &errors, &timeout)
        return ready != 0
        #else
        var request = pollfd(fd: descriptor, events: Int16(forWriting ? POLLOUT : POLLIN), revents: 0)
        let ready = poll(&request, 1, Self.pollInterval)
        return ready > 0 || (ready < 0 && errno != EINTR)
        #endif
    }

    /**
     Stop sending, and signal the end of the stream to the remote.

     Ends all waiting operations of this object. Can be called from any thread, and multiple times.
     The receiving direction stays open, so that the remaining data of the remote can be discarded
     before closing. Closing a socket with unread data would reset the connection,
     and the remote could lose data which was sent before.
     */
    func shutDown() {
        let isFirst = lock.withLock {
            defer { _isShutDown = true }
            return !_isShutDown
        }
        guard isFirst else {
            return
        }
        #if os(Windows)
        _ = shutdown(descriptor, SD_SEND)
        #else
        _ = shutdown(descriptor, Int32(SHUT_WR))
        #endif
    }

    // MARK: Information

    /// The port of the local end of the socket
    var localPort: UInt16? {
        var address = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard result == 0 else {
            return nil
        }
        // The port is stored in network byte order at offset 2, both for IPv4 and IPv6
        return withUnsafeBytes(of: &address) {
            UInt16($0[2]) << 8 | UInt16($0[3])
        }
    }

    // MARK: Helpers

    private static func create(_ address: addrinfo) throws -> SystemSocket {
        let descriptor = socket(address.ai_family, address.ai_socktype, address.ai_protocol)
        #if os(Windows)
        let failed = descriptor == INVALID_SOCKET
        #else
        let failed = descriptor < 0
        #endif
        guard !failed else {
            throw SocketError.last("socket")
        }
        let result = SystemSocket(descriptor: descriptor)
        try result.makeNonBlocking()
        return result
    }

    /// Resolve a host, and return the result for the first address for which `body` succeeds
    private static func withAddresses<T>(host: String, port: UInt16, passive: Bool, body: (addrinfo) throws -> T) throws -> T {
        #if os(Windows)
        guard winSockStartup == 0 else {
            throw SocketError("WSAStartup", code: winSockStartup)
        }
        #endif

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = Int32(SOCK_STREAM)
        #endif
        if passive {
            hints.ai_flags = AI_PASSIVE
        }

        var list: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &list)
        guard status == 0, let list else {
            #if os(Windows)
            throw SocketError("resolving \(host)", code: status)
            #else
            throw SocketError("resolving \(host)", reason: String(cString: gai_strerror(status)))
            #endif
        }
        defer { freeaddrinfo(list) }

        var lastError = SocketError("resolving \(host)", reason: "No addresses")
        for address in sequence(first: list, next: { $0.pointee.ai_next }) {
            do {
                return try body(address.pointee)
            } catch let error as SocketError {
                lastError = error
            }
        }
        throw lastError
    }

    private func makeNonBlocking() throws {
        #if os(Windows)
        var mode: u_long = 1
        // FIONBIO, which is not imported into Swift
        guard ioctlsocket(descriptor, Int32(bitPattern: 0x8004_667E), &mode) == 0 else {
            throw SocketError.last("ioctlsocket")
        }
        #else
        let flags = fcntl(descriptor, F_GETFL, 0)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) >= 0 else {
            throw SocketError.last("fcntl")
        }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        #endif
    }

    private func configureConnection() {
        // Send small messages immediately
        setOption(level: Int32(tcpProtocolLevel), name: TCP_NODELAY, value: 1)
        #if canImport(Darwin)
        setOption(level: SOL_SOCKET, name: SO_NOSIGPIPE, value: 1)
        #endif
    }

    private func setOption(level: Int32, name: Int32, value: Int32) {
        var value = value
        #if os(Windows)
        _ = withUnsafeBytes(of: &value) {
            setsockopt(descriptor, level, name, $0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32($0.count))
        }
        #else
        _ = setsockopt(descriptor, level, name, &value, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    /// The error of an asynchronous operation, like `connect`
    private func pendingError() -> Int32 {
        var value: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        #if os(Windows)
        let result = withUnsafeMutableBytes(of: &value) {
            getsockopt(descriptor, SOL_SOCKET, SO_ERROR, $0.baseAddress!.assumingMemoryBound(to: CChar.self), &length)
        }
        #else
        let result = getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &value, &length)
        #endif
        return result == 0 ? value : lastErrorCode()
    }
}

#if os(Windows)
private let tcpProtocolLevel = IPPROTO_TCP.rawValue
#else
private let tcpProtocolLevel = IPPROTO_TCP
#endif
