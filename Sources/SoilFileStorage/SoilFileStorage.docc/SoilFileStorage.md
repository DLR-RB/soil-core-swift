# ``SoilFileStorage``

Persist SOIL data in a directory tree on disk.

## Overview

``FileStorage`` follows the same semantics as `InMemoryStorage` from the `Soil` module, but persists the data to disk.
Each node of the data tree is represented by a directory,
and the samples of a node are stored (sorted by timestamp) in one or more files within the directory.

```swift
import Soil
import SoilFileStorage

let storage = FileStorage(directory: URL(filePath: "/path/to/data"))

await storage.accept(.integer(123), for: ["room", "light"]).wait()
let current = await storage.currentValue(for: ["room", "light"])
```

The storage conforms to `SynchronousStorage`, so each operation is completed before the function returns,
and the returned requests are already completed.

The format of the sample files is defined by a ``SampleFileFormat``,
and path components are converted to directory names by a ``DirectoryNaming``.
The same format and naming must be used every time a directory is opened.

## Topics

### Storage

- ``FileStorage``

### File Formats

- ``SampleFileFormat``
- ``BinarySampleFileFormat``
- ``TextSampleFileFormat``

### Directory Names

- ``DirectoryNaming``
- ``EscapedDirectoryNaming``
- ``PlainDirectoryNaming``
