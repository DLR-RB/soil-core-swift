# Execution Order

Understand when operations are performed, and how to wait for them.

## Overview

Operations like `accept`, `delete`, ``Observable/include(_:depth:)`` or ``Distributor/setReceiver(_:)`` return a ``Request``,
and are executed in the background.
**The execution order of these requests is not guaranteed.**

If an operation depends on a previous one (e.g. reading a value after storing it),
then wait for the previous request to complete:

```swift
await storage.accept(.integer(1), for: ["a"]).wait()
await storage.delete(path: ["a"], from: nil, to: nil, depth: nil).wait()
```

### Messages over connections

The same applies to messages received over a connection, which are processed concurrently.
SOIL makes no assumptions about the order of messages, and doesn't use acknowledgements.
If a component needs to know that an operation was performed, then this can be handled on the data layer,
e.g. by publishing a status value at a specific path.
