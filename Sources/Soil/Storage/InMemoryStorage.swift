
/**
 A simple storage implementation that keeps all values in memory.

 Internally, the storage is organized in a tree, with an array of all samples for a path stored in each node.

 The database storage is not optimized for extreme performance.
 Each sample for a tree node is inserted separately, which may result in many array operations, even if batch inserts may be possible.
 The assumption is that mostly current samples will be received, which can be appended to the sorted internal array of history values.
 */
public actor InMemoryStorage {

    /// The root node of the data tree, where all other data is stored
    private var root = SampleTree()

    /**
     Create an in-memory storage.
     */
    public init() { }

    /**
     Save the samples of a tree at a path.

     This function searches for the correct node in the tree, and inserts the tree.
     This includes inserting the provided values at the node, and then traversing the provided tree further, until all samples are stored.
     - Parameter tree: The tree with the samples to store.
     - Parameter path: The path of the tree.
     */
    private func receiveInternal(_ tree: SampleTree, for path: Path) {
        root.modifyNode(at: path) { $0.save(tree) }
    }

    /**
     Delete data from the storage.

     The function searches for the correct node in the tree,
     and removes all applicable values from the historic samples at this node.
     - Parameter path: The path of the node targeted for the delete.
     - Parameter start: The start of the interval to delete (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the interval to delete (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter depth: The number of levels to include for deletion below the given path
     - Parameter limit: The maximum number of samples to delete for each node, in sort order (`nil` deletes all matching samples)
     */
    private func deleteInternal(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limit: Int?) {
        // Negative limits are treated as zero
        root.modifyExistingNode(at: path) { $0.delete(from: start, to: end, depth: depth, limit: limit.map { max(0, $0) }) }
    }
}

// MARK: Storage

extension InMemoryStorage: Storage {

    /**
     Save the samples of a tree at a path.

     This function searches for the correct node in the tree, and inserts the tree.
     This includes inserting the provided values at the node, and then traversing the provided tree further, until all samples are stored.
     - Parameter tree: The tree with the samples to store.
     - Parameter path: The path of the tree.
     - Returns: The request, if the caller wants to wait for completion
     */
    @discardableResult
    public nonisolated func accept(_ tree: SampleTree, for path: Path) -> any Request {
        AsyncRequest {
            await self.receiveInternal(tree, for: path)
        }
    }

    /**
     Get the tree of a path within a date range, including sub-paths

     For each node, this function returns the samples in the specified date range.
     - Parameter path: The requested path
     - Parameter start: The start of the requested interval (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the requested interval (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter depth: The number of levels in the sub-tree to include
     - Parameter limitPerNode: The maximum number of values to return for each node in the tree (defaults to `nil`, e.g. no limit)
     - Returns: The tree with the samples of each node, sorted and limited as described in ``Provider``.
     */
    public func tree(
        for path: Path,
        from start: Timestamp? = nil,
        to end: Timestamp? = nil,
        depth: Int? = nil,
        limitPerNode: Int? = nil
    ) async -> SampleTree {
        root.existingNode(for: path)?.tree(from: start, to: end, depth: depth, limitPerNode: limitPerNode) ?? SampleTree.empty
    }

    /**
     Delete data from the storage.

     The function searches for the correct node in the tree,
     and removes all applicable values from the historic samples at this node.
     - Parameter path: The path of the node targeted for the delete.
     - Parameter start: The start of the interval to delete (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the interval to delete (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter depth: The number of levels to include for deletion below the given path
     - Parameter limitPerNode: The maximum number of samples to delete for each node, in sort order (`nil` deletes all matching samples)
     - Returns: A request that can be used to wait until completion
     */
    @discardableResult
    public nonisolated func delete(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any Request {
        AsyncRequest {
            await self.deleteInternal(path: path, from: start, to: end, depth: depth, limit: limitPerNode)
        }
    }
}
