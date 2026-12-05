/**
 A component that provides all operations required to store, retrieve, and delete data
 */
public protocol Storage: Provider, Receiver {

    /**
     Delete data from the storage.

     The samples to delete are selected with the same rules as for ``Provider/tree(for:from:to:depth:limitPerNode:)``.
     If `limitPerNode` is set, then only the first `limitPerNode` samples of each node (in sort order) are deleted.
     For example, a limit of `1` without `start` and `end` deletes the newest sample of each node.
     A limit of `0` deletes no samples.

     - Parameter path: The path of the node targeted for the delete.
     - Parameter start: The start of the interval to delete (exclusive, `nil` meaning from beginning of time)
     - Parameter end: The end of the interval to delete (inclusive, `nil` meaning to end of time)
     - Parameter depth: The number of levels to include for deletion below the given path
     - Parameter limitPerNode: The maximum number of samples to delete for each node (`nil` deletes all matching samples)
     - Returns: A request that can be used to wait until completion
     */
    @discardableResult
    func delete(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any Request
}

extension Storage {

    /**
     Delete all samples in an interval from the storage.
     - Parameter path: The path of the node targeted for the delete.
     - Parameter start: The start of the interval to delete (exclusive, `nil` meaning from beginning of time)
     - Parameter end: The end of the interval to delete (inclusive, `nil` meaning to end of time)
     - Parameter depth: The number of levels to include for deletion below the given path
     - Returns: A request that can be used to wait until completion
     */
    @discardableResult
    public func delete(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?) -> any Request {
        delete(path: path, from: start, to: end, depth: depth, limitPerNode: nil)
    }

    /**
     Delete data from the storage.
     - Parameter start: The start of the interval to delete (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the interval to delete (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter depth: The number of levels to include for deletion below the given path
     - Returns: A request that can be used to wait until completion
     */
    @discardableResult
    func delete(from start: Timestamp?, to end: Timestamp?, depth: Int?) -> any Request {
        delete(path: [], from: start, to: end, depth: depth, limitPerNode: nil)
    }
}
