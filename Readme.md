# SOIL (States/Outputs/Inputs/Logic)

[![CI](https://github.com/DLR-RB/soil-core-swift/actions/workflows/ci.yml/badge.svg)](https://github.com/DLR-RB/soil-core-swift/actions/workflows/ci.yml)
[![Swift versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FDLR-RB%2Fsoil-core-swift%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/DLR-RB/soil-core-swift)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FDLR-RB%2Fsoil-core-swift%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/DLR-RB/soil-core-swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE.txt)

This package contains an implementation of the SOIL core framework written in [Swift](https://swift.org).
It provides the definitions, protocols and commonly used functions to build SOIL components.

For more information about the concepts, see the [SOIL documentation repository](https://github.com/DLR-RB/soil-documentation).
The API documentation is available on the [Swift Package Index](https://swiftpackageindex.com/DLR-RB/soil-core-swift/documentation/soil).

## Purpose

SOIL is a component model for building modular, network-transparent data systems.
This core library defines the abstractions that make it possible to compose components
that exchange *timestamped values* over *hierarchical paths*, whether in-process or across
a network.

In particular, this core library provides:

- **Primitives**: values, paths, samples, timestamps and sample trees
- **Storage** interface definitions and an in-memory database
- **Components** to track subscriptions (both from external components and code)
- **Request tracking** and timeout handling for network calls
- **Access control** interfaces
- **Transport layer** definitions and encoding interfaces
- **Connection adapters** to expose local components over connections, and to use remote
  components as if they were local

The core protocols are:

| Protocol         | Description                                                        |
| ---------------- | ------------------------------------------------------------------ |
| `Receiver`       | Receives values that are sent to it, without being asked.          |
| `Provider`       | Provides values in response to a time-range request.               |
| `Storage`        | Stores and retrieves timestamped data (`Receiver` + `Provider`).   |
| `Observable`     | Tracks and responds to subscriptions.                              |
| `Distributor`    | Forwards data to attached receivers.                               |

The package contains three libraries:

| Product           | Description                                                        |
| ----------------- | ------------------------------------------------------------------ |
| `Soil`            | The core protocols, primitives, in-memory storage and connections. |
| `SoilFileStorage` | A storage that persists the data in a directory tree on disk.      |
| `SoilSocket`      | A TCP client and server to use components over a network.          |

## Installation

This package supports [Swift Package Manager](https://swift.org/package-manager/).
Add the package as a dependency in your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/DLR-RB/soil-core-swift.git", from: "1.1.0")
],
```

and add the products to any target that needs them:

```swift
targets: [
    .target(
        name: "MyComponent",
        dependencies: [
            .product(name: "Soil", package: "soil-core-swift"),
            .product(name: "SoilFileStorage", package: "soil-core-swift"), // Optional
            .product(name: "SoilSocket", package: "soil-core-swift"), // Optional
        ]
    )
]
```

Alternatively, add it through Xcode via *File ▸ Add Package Dependencies…* and entering the repository URL.

**Supported platforms:** macOS 13+, iOS 15+, tvOS 15+, watchOS 8+, Linux, Windows (Swift 6.2+).

## Basic Usage

A component is typically a type that conforms to `Receiver`, `Provider`, and/or
`Observable`. The simplest building block is an in-memory storage:

```swift
import Soil

let storage = InMemoryStorage()

// Receive a value without being asked for it, and wait until it is stored
await storage.accept(.integer(123), for: ["my", "value"], at: .current()).wait()

// Read the current value of a path
let current = await storage.currentValue(for: ["my", "value"])
// current == .integer(123)
```

Operations like `accept` return a `Request` and are executed in the background.
**The execution order of these requests is not guaranteed**, so wait for a request
if a later operation depends on it.

Swift types can be stored directly, either as a single value (`ValueConvertible`) or spread over a tree of paths (`SampleTreeConvertible`):

```swift
struct Position: Codable, ValueConvertible {
    var x: Double
    var y: Double
}

try await storage.accept(Position(x: 1, y: 2), for: ["robot", "position"]).wait()
let position = await storage.currentValue(for: ["robot", "position"], as: Position.self)
```

Local components can be exposed over a connection with `Hosted*` types (e.g. `HostedStorage`),
and remote components can be used as if they were local with `Remote*` types (e.g. `RemoteStorage`):

```swift
let host = await hostConnection.apply(framing: SyncByteLengthFraming(), encoding: JsonMessageEncoding())
let hosted = await HostedStorage(hosting: InMemoryStorage(), through: host)

let client = await clientConnection.apply(framing: SyncByteLengthFraming(), encoding: JsonMessageEncoding())
let remoteStorage = await RemoteStorage(connection: client)
```

The `SoilSocket` library provides these connections over TCP, using `TcpServer` and `TcpClient`.
The connections are neither encrypted nor authenticated, so only use them in trusted networks.

> **Note:** For WebSockets there is a [separate package](https://christophhagen.de/soil-websocket-swift).
> For other transports, provide a type conforming to `StreamConnection` or `FrameConnection`.

### Guides

The documentation contains detailed guides:

- [Execution Order](https://swiftpackageindex.com/DLR-RB/soil-core-swift/documentation/soil/executionorder): When operations are performed, and how to wait for them
- [Working with Swift Types](https://swiftpackageindex.com/DLR-RB/soil-core-swift/documentation/soil/workingwithswifttypes): Storing Swift types and encoding values
- [Storing Trees](https://swiftpackageindex.com/DLR-RB/soil-core-swift/documentation/soil/storingtrees): Spreading Swift types over a tree of paths
- [Connecting Components](https://swiftpackageindex.com/DLR-RB/soil-core-swift/documentation/soil/connectingcomponents): Hosting and using components over connections
- [SoilFileStorage](https://swiftpackageindex.com/DLR-RB/soil-core-swift/documentation/soilfilestorage): Persisting data on disk
- [SoilSocket](https://swiftpackageindex.com/DLR-RB/soil-core-swift/documentation/soilsocket): TCP connections between components

## Development

```sh
swift build   # compile the library
swift test    # run the test suite
```

The documentation catalogs are located in `Sources/Soil/Soil.docc`, `Sources/SoilFileStorage/SoilFileStorage.docc` and
`Sources/SoilSocket/SoilSocket.docc`.
To preview the documentation, open the package in Xcode and select *Product ▸ Build Documentation*.

## Copyright and license

### Copyright

SOIL Core Implementation in Swift (soil-core-swift)

Copyright 2026 DLR - Deutsches Zentrum für Luft- und Raumfahrt e.V.

This product was developed at DLR - GSOC (German Space Operations Center at the German Aerospace Center DLR, https://www.dlr.de/).

### License

This repository is provided under the [MIT license](LICENSE.txt).

## Contributing

Contributions to this project are welcome.
You may open issues, fix or expand documentation, provide new functionality or create more and better tests.
If you have a minor contribution you can open a pull request right away.
For any major contribution please open an issue first or discuss with the repository maintainer.
Please also note that you need to fill out and sign a [contributor license agreement](SOIL%20Individual%20Contributor%20Agreement.pdf).
