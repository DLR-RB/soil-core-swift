
/**
 A component that can provide values.

 The term `provider` was chosen to emphasize the fact that this type of component does not
 send values by itself, but makes data available when requested.

 - Note: In other contexts, a provider may also be called a data source, sender, producer, publisher, transmitter, or writer.
 */
public protocol Provider: Sendable {

    /**
     Read a data tree for a given path within a given interval.

     This is the singular function to serve all data retrieval needs.

     The sort order of the result is:
     - descending (newest first), if `start = nil`
     - ascending (oldest first), if `start != nil` and `end = nil`
     - ascending, if `start < end`
     - descending, if `start > end`
     - no samples, if `start == end`

     The `limitPerNode` is applied in sort order.

     ### Samples without timestamp

     A sample without a timestamp is the current value of a node, and there can be at most one for each node.
     When selecting and sorting samples, it is treated as having the timestamp "end of time".
     It is therefore only selected if `end` is `nil`, and is the newest sample of the node.
     Providers may set the timestamp to the current time (e.g. when storing a sample), but are not required to do so,
     since simple providers may only provide current values, and may not have a clock.

     ### Unique timestamps

     A node holds at most one sample for each timestamp.
     Storing a sample with the timestamp of an existing sample replaces the existing one.

     - Parameter path: The requested path.
     - Parameter start: The start of the requested interval (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the requested interval (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter depth: The number of levels below the path to include in the result
     - Parameter limitPerNode: The maximum number of values to return for each node of the tree (defaults to `nil`, e.g. no limit)
     - Returns: The tree with the given depth, limited to the maximum count per node, for the requested interval.
     - Note: This function is `async`, because providing the data may take some time.
       It could be retrieved over a network, from an otherwise slow database, or from other components.
     */
    func tree(for path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) async -> any SampleTree
}

extension Provider {

    /**
     Get the values of a path at a specific point in time, including sub-paths

     For each node, this function returns the most recent sample that is before or at the specified date.
     - Parameter path: The requested path
     - Parameter date: The point in time which is requested (inclusive, `nil` indicates the current time).
     - Parameter depth: The number of levels in the sub-tree to include
     - Returns: The sample containing the current values of the requested sub-tree.
     */
    public func tree(for path: Path = [], beforeOrAt time: Timestamp, depth: Int? = nil) async -> any SampleTree {
        await tree(for: path, from: nil, to: time, depth: depth, limitPerNode: 1)
    }

    /**
     Provides the values in a given date range for a path, regardless of the value type.

     The sort order of the result is:
     - descending (newest first), if `start = nil`
     - ascending (oldest first), if `start != nil` and `end = nil`
     - ascending, if `start < end`
     - descending, if `start > end`
     - no samples, if `start == end`

     The `limit` is applied in sort order.

     - Parameter path: The requested path.
     - Parameter start: The start of the requested interval (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the requested interval (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter limit: The maximum number of values to return (defaults to `nil`, e.g. no limit)
     - Returns: The values in the range, limit to the maximum count
     */
    public func samples(for path: Path = [], from start: Timestamp? = nil, to end: Timestamp? = nil, limit: Int? = nil) async -> [Sample] {
        await tree(for: path, from: start, to: end, depth: 0, limitPerNode: limit).samples
    }

    /**
     Get the value for a path at a specific point in time.
     - Parameter path: The requested path
     - Parameter date: The point in time for which the value is requested (inclusive, `nil` indicates the most recent sample)
     - Returns: If present: The most recent value for the path where the timestamp is before the provided date.
     */
    public func sample(for path: Path = [], beforeOrAt date: Timestamp) async -> Sample? {
        await tree(for: path, from: nil, to: date, depth: 0, limitPerNode: 1).samples.first
    }

    /**
     Get the current value for a path.
     - Parameter path: The requested path
     - Returns: The newest value for the path, if present
     */
    public func currentValue(for path: Path = []) async -> Value? {
        await currentSample(for: path)?.value
    }

    /**
     Get the current value for a path, converted to a specific type.
     - Parameter path: The requested path
     - Parameter type: The type to convert the value to
     - Returns: The most recent value for the path, if present and convertible to the type
     */
    public func currentValue<T: ValueConvertible>(for path: Path = [], as type: T.Type = T.self) async -> T? {
        await currentSample(for: path)?.value(as: type)
    }

    /**
     Provides the values in a given date range for a path, converted to a specific type.

     The sort order and limit are applied as for ``samples(for:from:to:limit:)``.
     Samples which can't be converted to the type are skipped.

     - Parameter path: The requested path.
     - Parameter type: The type to convert the values to
     - Parameter start: The start of the requested interval (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the requested interval (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter limit: The maximum number of samples to request (defaults to `nil`, e.g. no limit)
     - Returns: The converted values in the range, with their timestamps
     */
    public func values<T: ValueConvertible>(for path: Path = [], as type: T.Type = T.self, from start: Timestamp? = nil, to end: Timestamp? = nil, limit: Int? = nil) async -> [(value: T, timestamp: Timestamp?)] {
        await samples(for: path, from: start, to: end, limit: limit).compactMap { sample in
            sample.value(as: type).map { ($0, sample.timestamp) }
        }
    }

    /**
     Get the current value for a path.

     The current value is the newest sample of the node, which is requested without `start` and `end`, and a limit of `1`.
     - Parameter path: The requested path
     - Returns: The newest sample for the path, if present
     */
    public func currentSample(for path: Path = []) async -> Sample? {
        await tree(for: path, from: nil, to: nil, depth: 0, limitPerNode: 1).samples.first
    }

    /**
     Get the current values of a path, including sub-paths up to a given depth

     The current value of a node is its newest sample, which is requested without `start` and `end`, and a limit of `1`.
     - Parameter path: The requested path
     - Parameter depth: The number of levels in the sub-tree to include
     - Returns: The sample containing the current values of the requested sub-tree.
     */
    public func currentTree(for path: Path = [], depth: Int? = nil) async -> any SampleTree {
        await tree(for: path, from: nil, to: nil, depth: depth, limitPerNode: 1)
    }

    /**
     Get the current values of a path and all sub-paths, converted to a specific type.
     - Parameter path: The requested path
     - Parameter type: The type to convert the tree to
     - Returns: The converted tree, or `nil`, if the tree can't be converted to the type
     */
    public func currentTree<T: SampleTreeConvertible>(for path: Path = [], as type: T.Type = T.self) async -> T? {
        T(sampleTree: await currentTree(for: path))
    }
}
