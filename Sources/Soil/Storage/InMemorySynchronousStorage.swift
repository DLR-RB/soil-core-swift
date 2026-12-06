import Foundation

/**
 A simple synchronous storage that keeps all samples in memory.

 The storage keeps the full history of each path, and follows the same semantics as `InMemoryStorage`,
 but provides synchronous access as required by ``SynchronousStorage``.
 It is intended for testing and prototyping. Use a persistent storage for production.
 While `InMemoryStorage` relies on `actor` for synchronization, this implementation uses `NSLock` internally.
 */
public final class InMemorySynchronousStorage: SynchronousStorage, @unchecked Sendable {

    /// The root of the data tree, protected by `lock`
    private var root = SampleTree()

    /// The lock to synchronize access from multiple threads
    private let lock = NSLock()

    /**
     Create an empty in-memory storage.
     */
    public init() { }

    // MARK: Provider

    public func tree(for path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> SampleTree {
        lock.withLock {
            root.existingNode(for: path)?.tree(from: start, to: end, depth: depth, limitPerNode: limitPerNode) ?? SampleTree()
        }
    }

    // MARK: Receiver

    @discardableResult
    public func accept(_ tree: SampleTree, for path: Path) -> any Request {
        lock.withLock {
            root.modifyNode(at: path) { $0.save(tree) }
        }
        return CompletedRequest()
    }

    // MARK: Storage

    @discardableResult
    public func delete(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any Request {
        lock.withLock {
            // Negative limits are treated as zero
            root.modifyExistingNode(at: path) { $0.delete(from: start, to: end, depth: depth, limit: limitPerNode.map { max(0, $0) }) }
        }
        return CompletedRequest()
    }
}
