/**
 Shares a single storage between multiple observing clients.

 An ``ObservingStorage`` only supports a single receiver, so it can't serve multiple clients with different subscriptions.
 This component stores all data once in the wrapped storage, and then distributes it to each client,
 filtered by the client's own subscription rules.

 Create clients with ``makeClient()``.
 Each client is an ``ObservableStorage`` with its own receiver and subscriptions.
 Data written through any client is stored and then forwarded to all clients (including the writer) whose subscriptions match.

 Clients are only weakly referenced by the shared storage, and are automatically removed when they are deallocated.
 Each client keeps the shared storage alive.

 Each client has its own delivery queue, so that a slow receiver does not delay the delivery to other clients,
 or the writers of new data. Data is delivered to each client in the order in which it was stored.
 The queue of a client is not bounded, so a receiver that is permanently slower than the incoming data
 will cause the pending data to grow.
 */
public actor SharedObservingStorage {

    /// The storage containing the data for all clients
    nonisolated let storage: any Storage

    /// The registered clients, indexed by their unique id
    private var clients: [UInt64 : WeakClient] = [:]

    /// The id to assign to the next client
    private var nextClientId: UInt64 = 0

    /**
     Create a shared storage.
     - Parameter storage: The storage to store the data of all clients
     */
    public init(wrapping storage: any Storage) {
        self.storage = storage
    }

    /**
     Create a new client of the shared storage.

     The client is registered until it is deallocated.
     - Returns: A new client with an empty subscription and no receiver
     */
    public func makeClient() -> Client {
        let id = nextClientId
        nextClientId += 1
        let client = Client(id: id, shared: self)
        clients[id] = WeakClient(client)
        return client
    }

    /// The number of clients currently registered
    var clientCount: Int {
        clients.values.count { $0.client != nil }
    }

    /**
     Remove a client.

     Called when a client is deallocated.
     A unique id is used instead of the object identity,
     since a new client could be allocated at the same address before the removal is executed.
     */
    private func removeClient(id: UInt64) {
        clients[id] = nil
    }

    /**
     Store data, and queue it for distribution to all clients.
     - Parameter tree: The tree to store
     - Parameter path: The path of the tree
     */
    private func store(_ tree: any SampleTree, for path: Path) async {
        guard !tree.isEmpty else {
            return
        }
        await storage.accept(tree, for: path).wait()

        // Enqueueing is synchronous, so that slow receivers don't block the distribution
        for (id, entry) in clients {
            guard let client = entry.client else {
                clients[id] = nil
                continue
            }
            client.enqueue(tree, for: path)
        }
    }
}

extension SharedObservingStorage {

    /**
     The view of a single client on a shared storage.

     A client has its own receiver and subscription rules.
     Data accepted by the client is stored in the shared storage, and then distributed to all matching clients.
     Data requests and deletes are forwarded directly to the shared storage.
     */
    public final class Client: ObservableStorage {

        /// The data queued for delivery to the receiver
        private struct Delivery: Sendable {
            let tree: any SampleTree
            let path: Path
        }

        /// The unique id of the client within the shared storage
        private let id: UInt64

        /// The shared storage, kept alive by the client
        private let shared: SharedObservingStorage

        /// Tracks the subscriptions and the receiver
        private let subscriptions: ObservingStorage

        /// The queue of data to deliver to the receiver
        private let deliveries: AsyncStream<Delivery>.Continuation

        fileprivate init(id: UInt64, shared: SharedObservingStorage) {
            self.id = id
            self.shared = shared
            let subscriptions = ObservingStorage(wrapping: shared.storage)
            self.subscriptions = subscriptions

            let (stream, continuation) = AsyncStream.makeStream(of: Delivery.self)
            self.deliveries = continuation

            // Deliver the queued data in order.
            // The task must not capture the client, so that it can be deallocated.
            Task {
                for await delivery in stream {
                    await subscriptions.distribute(tree: delivery.tree, path: delivery.path)
                }
            }
        }

        deinit {
            // Ends the delivery task after the remaining data was delivered
            deliveries.finish()
            Task { [shared, id] in
                await shared.removeClient(id: id)
            }
        }

        /**
         Queue data for delivery to the receiver, if it matches the subscriptions.
         - Parameter tree: The tree to distribute
         - Parameter path: The path of the tree
         */
        fileprivate func enqueue(_ tree: any SampleTree, for path: Path) {
            deliveries.yield(Delivery(tree: tree, path: path))
        }

        // MARK: Storage

        /**
         Store data in the shared storage, and distribute it to all matching clients.

         The returned request completes when the data is stored and queued for distribution to all clients,
         but not necessarily delivered to the receivers.
         - Parameter tree: The tree to store
         - Parameter path: The path of the tree
         - Returns: A request to wait until the data is stored
         */
        @discardableResult
        public func accept(_ tree: any SampleTree, for path: Path) -> any Request {
            AsyncRequest { [shared] in
                await shared.store(tree, for: path)
            }
        }

        public func tree(for path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) async -> any SampleTree {
            await shared.storage.tree(for: path, from: start, to: end, depth: depth, limitPerNode: limitPerNode)
        }

        @discardableResult
        public func delete(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any Request {
            shared.storage.delete(path: path, from: start, to: end, depth: depth, limitPerNode: limitPerNode)
        }

        // MARK: Observable

        @discardableResult
        public func setReceiver(_ receiver: (any Receiver)?) -> any Request {
            subscriptions.setReceiver(receiver)
        }

        public func getReceiver() async -> (any Receiver)? {
            await subscriptions.getReceiver()
        }

        @discardableResult
        public func include(_ path: Path, depth: Int?) -> any Request {
            subscriptions.include(path, depth: depth)
        }

        @discardableResult
        public func exclude(_ path: Path, depth: Int?) -> any Request {
            subscriptions.exclude(path, depth: depth)
        }

        @discardableResult
        public func deleteRules(at path: Path, depth: Int?) -> any Request {
            subscriptions.deleteRules(at: path, depth: depth)
        }

        public func isSubscribed(to path: Path) async -> Bool {
            await subscriptions.isSubscribed(to: path)
        }

        public func reduce(_ tree: any SampleTree, at path: Path) async -> (any SampleTree)? {
            await subscriptions.reduce(tree, at: path)
        }
    }
}

/// A weak reference to a client, so that clients are not kept alive by the shared storage
private final class WeakClient {

    weak var client: SharedObservingStorage.Client?

    init(_ client: SharedObservingStorage.Client) {
        self.client = client
    }
}
