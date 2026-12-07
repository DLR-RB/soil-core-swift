# Storing Trees

Spread Swift types over a tree of paths.

## Overview

While ``ValueConvertible`` types are stored as a single value, types conforming to ``SampleTreeConvertible``
are spread over a tree, so that other components can read and subscribe to individual parts.
`Codable` types only need to declare the conformance: keyed properties become child nodes,
and all other values (including lists) are stored at their node.
``ValueConvertible`` types are stored as a single value at the root node.

```swift
struct Robot: Codable, SampleTreeConvertible {
    var name: String       // Stored at ["robot", "name"]
    var position: Position // Stored at ["robot", "position", "x"] and ["robot", "position", "y"]
}

try await storage.accept(tree: Robot(name: "R2", position: .init(x: 1, y: 2)), for: ["robot"]).wait()
let robot = await storage.currentTree(for: ["robot"], as: Robot.self)

// Updates to individual nodes are reflected in the converted value
await storage.accept(5.0, for: ["robot", "position", "y"]).wait()
```

### Tree nodes

A ``TreeStorageNode`` only accepts and returns trees of a single type:

```swift
let node = storage.treeNode(at: ["robot"], as: Robot.self)
try await node.set(Robot(name: "C3PO", position: .init(x: 0, y: 0))).wait()
let current = await node.value() // Robot?
```

Trees can also be sent directly using `Message.tree(_:for:)`.
