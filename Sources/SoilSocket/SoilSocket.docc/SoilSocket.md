# ``SoilSocket``

Use SOIL components over TCP connections.

## Overview

``TcpServer`` accepts connections, and ``TcpClient`` connects to a server.
Both provide connections which conform to `StreamConnection` from the `Soil` library,
so that a framing and a message encoding can be applied to them.

```swift
import Soil
import SoilSocket

let client = TcpClient(host: "localhost", port: 8000)
if let connection = await client.connect() {
    let messages = await connection.apply(framing: SyncByteLengthFraming(), encoding: BinaryMessageEncoding())
    let storage = await RemoteStorage(connection: messages)
}
```

### Server

A server passes each new connection to a callback, which must be registered before the server is started.
The following example makes one storage available to all clients:

```swift
import Soil
import SoilSocket

/// Hosts a storage for all clients of a server
actor StorageHost {

    private let storage = InMemoryStorage()

    /// Components hold their receivers weakly, so the hosts must be kept alive
    private var hosts: [ObjectIdentifier: HostedStorage] = [:]

    func add(_ connection: TcpConnection) async {
        let id = ObjectIdentifier(connection)
        let messages = await connection.apply(framing: SyncByteLengthFraming(), encoding: BinaryMessageEncoding())
        hosts[id] = await HostedStorage(hosting: storage, through: messages)
        await connection.onClose { [weak self] in
            Task { await self?.remove(id) }
        }
    }

    private func remove(_ id: ObjectIdentifier) {
        hosts[id] = nil
    }
}

let host = StorageHost()
let server = TcpServer(port: 8000)
await server.onNewConnection { connection in
    Task { await host.add(connection) }
}
guard await server.start() else {
    fatalError("Failed to start the server")
}
```

The server keeps all connections until they are closed, or the server is stopped with `await server.stop()`.

By default, the server accepts IPv4 connections on all interfaces.
Pass `host` to listen on a specific interface, e.g. `"127.0.0.1"` for local connections only, or `"::1"` for IPv6.
With `port: 0` any free port is used, which can be read from `boundPort`.

### Raw bytes

Connections can also be used without the SOIL message layers.
Received bytes are passed to a `StreamReceiver`, which must be kept alive by the caller:

```swift
actor Printer: StreamReceiver {

    nonisolated func accept(bytes: [UInt8]) -> any Request {
        AsyncRequest { await self.print(bytes) }
    }

    private func print(_ bytes: [UInt8]) {
        Swift.print("Received \(bytes.count) bytes")
    }
}

let printer = Printer()
await connection.setReceiver(printer).wait()
await connection.send(bytes: [1, 2, 3]).wait()
```

The bytes of a stream arrive in arbitrary chunks, so use a framing if message boundaries matter.

### Logging

`TcpServer`, `TcpClient` and `connect(logger:)` accept a SOIL `Logger`, which receives connection events and errors.
Operations don't throw: a failed `start()` returns `false`, a failed `connect()` returns `nil`,
and the reason is passed to the logger.

### Lifetime

A connection is closed when it is deallocated.
A ``TcpServer`` keeps its connections until they are closed or the server is stopped,
while connections of a ``TcpClient`` must be kept alive by the caller.

Receivers are referenced weakly, so hosted components like `HostedStorage` must be kept alive
for as long as their connection is used.

### Order and backpressure

Bytes are sent in the order of the calls to ``TcpConnection/send(bytes:)``, even if the requests are not awaited.
Received bytes are only read once the receiver has processed the previous ones, which slows down fast senders.
Data arriving before the first receiver is set is buffered.

### Security

The connections are neither encrypted nor authenticated, so they should only be used in trusted networks,
or be secured otherwise (e.g. with a VPN or an SSH tunnel).

### Limitations

- **No reconnection:** A closed connection stays closed. Use `onClose(perform:)` to connect again.
- **Unbounded send buffer:** ``TcpConnection/send(bytes:)`` queues data without limit. Await the returned requests if the remote may be slow.
- **Scaling:** Each connection uses a dedicated thread for receiving, which is suited for tens to hundreds of connections.
- **Apple platforms:** Apps may need the local network permission on iOS, and watchOS restricts
  the use of sockets on devices (see [TN3135](https://developer.apple.com/documentation/technotes/tn3135-low-level-networking-on-watchos)).

## Topics

### Connecting

- ``TcpServer``
- ``TcpClient``
- ``TcpConnection``
