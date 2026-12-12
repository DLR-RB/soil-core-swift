
/**
 Expose a storage over a transport interface.

 The class can be used to provide access to a storage interface via a remote connection.
 Request messages received over the connection are processed, and the requested data is returned.
 Data received over the connection is inserted into the provided storage.
 Deletion requests are also executed.

 - Note: Received messages are processed concurrently, so the execution order is not guaranteed.
   A request received after a data message may be processed before the data is stored.
 */
public actor HostedStorage {

    /// The storage that is exposed over the connection
    private let storage: any Storage

    /// The connection over which the storage is hosted
    public let connection: any MessageConnection

    /**
     Create a hosted storage.
     - Parameter storage: The storage to expose
     - Parameter connection: The connection over which the storage should be accessible.
     */
    public init(hosting storage: any Storage, through connection: any MessageConnection) async {
        await self.init(hosting: storage, through: connection, receivingFromConnection: true)
    }

    /**
     Create a hosted storage.
     - Parameter storage: The storage to expose
     - Parameter connection: The connection over which the storage should be accessible.
     - Parameter receivingFromConnection: Set to `false` if the messages of the connection are delivered by another receiver.
       This prevents intermediate receivers being set on the connection,
       which would receive messages held by the connection (e.g. for ``HostedObservableStorage``).
     */
    init(hosting storage: any Storage, through connection: any MessageConnection, receivingFromConnection: Bool) async {
        self.storage = storage
        self.connection = connection

        // Register to receive messages from the component
        if receivingFromConnection {
            await connection.setReceiver(self).wait()
        }
    }

    /**
     Send a message to the component.
     - Parameter message: The message to send.
     - Note: If no message callback is available, then the message is discarded.
     - Returns: The request to send the message
     */
    @discardableResult
    private func send(_ message: Message) -> any Request {
        connection.send(message: message)
    }

    // MARK: Response handling

    /**
     Process a data message by inserting the data into the storage.

     The `id` of data messages is not used, since SOIL has no acknowledgements.
     - Parameter message: The received data message
     */
    private func didReceive(data message: Message) async {
        // Note: We know that the message is a data message
        // Schedule the insert
        let request = storage.accept(message.data, for: message.path)

        // Wait for the insert, so that the request of the received message completes after the data is stored.
        // Note: This does not guarantee that subsequent messages are processed after the insertion.
        await request.wait()
    }

    /**
     Processing point for all data requests.
     - Parameter message: The data request
     */
    private func didReceive(request message: Message) async {
        // Negative counts are treated as zero
        let limit = message.count.map { max(0, $0) }
        // TODO: Schedule this on another thread to not block other requests in the meantime?
        let tree = await storage.tree(
            for: message.path,
            from: message.time,
            to: message.end,
            depth: message.depth,
            limitPerNode: limit)

        // Requests without an id produce responses without an id
        let id = message.id

        guard limit != 0 else {
            // A count of zero requests the existing nodes without samples, which are sent in a single message
            send(.tree(tree, for: message.path, inResponseTo: id, totalMessages: 1))
            return
        }

        let count = tree.numberOfNodesWithSamples
        guard count > 0 else {
            // Without data (also if access is restricted), a single empty message is sent
            send(.samples([], for: message.path, inResponseTo: id, totalMessages: 1))
            return
        }

        // The count is set in every message of the response, also if the request has no id
        send(tree: tree, path: message.path, request: id, count: count)
    }

    /**
     Send the contents of a tree as individual data messages per node.
     - Parameter tree: The tree to send
     - Parameter path: The path of the tree root in the data model
     - Parameter request: The id to include in the response
     - Parameter count: The total number of messages to be indicated in each message.
     */
    private func send(tree: SampleTree, path: Path, request: Int?, count: Int?) {
        if !tree.samples.isEmpty {
            // Nodes without samples are omitted, which is allowed for requests with a count other than zero
            let message = Message.samples(tree.samples, for: path, inResponseTo: request, totalMessages: count)
            send(message)
        }
        // Recurse into sub-trees, but keep the total count
        for (childPath, child) in tree.children {
            send(tree: child, path: path + [childPath], request: request, count: count)
        }
    }

    /**
     The central point to process deletion requests received over the connection.
     - Parameter message: The deletion request message received over the connection.
     - Note: This function waits for the deletion to be completed. No response is sent.
     */
    private func didReceive(deletion message: Message) async {
        // Schedule the deletion
        // Negative counts are treated as zero
        let limit = message.count.map { max(0, $0) }
        let request = storage.delete(path: message.path, from: message.time, to: message.end, depth: message.depth, limitPerNode: limit)

        // Wait for the deletion, so that the request of the received message completes after the data is deleted.
        // Note: This does not guarantee that subsequent messages are processed after the deletion.
        await request.wait()
    }
}

// MARK: Receiver

extension HostedStorage: MessageReceiver {

    /**
     The central point where all received messages are processed.
     - Parameter message: The message received over the connection.
     - Note: This function is called automatically by the connection, and should not be called manually.
     */
    @discardableResult
    public nonisolated func accept(message: Message) -> any Request {
        AsyncRequest {
            await self.didReceive(message: message)
        }
    }

    private func didReceive(message: Message) async {
        switch message.type {
        case .data:
            await didReceive(data: message)
        case .request:
            await didReceive(request: message)
        case .deletionRequest:
            await didReceive(deletion: message)
        case .subscriptionInclusion, .subscriptionDeletion, .subscriptionExclusion:
            break
        }
    }
}

// MARK: Storage

extension HostedStorage: Storage {

    /**
     Receive a request to store a tree for a path.

     The provided tree can contain multiple values for each node, and be of arbitrary depth.

     Components may choose to ignore parts of the tree due to access rights or other reasons.
     - Parameter tree: The tree to store.
     - Parameter path: The path of the root node of the provided tree
     - Returns: A request handle, to optionally wait until the data is stored.
     - Note: This function is not marked `async`, because it is viewed as a request to store data.
       The data does not actually need to be stored when the function returns, and should return as fast as possible.
       To wait until the data is stored, wait for the returned request.
     */
    @discardableResult
    public nonisolated func accept(_ tree: SampleTree, for path: Path) -> any Request {
        storage.accept(tree, for: path)
    }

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

     - Parameter path: The requested path.
     - Parameter start: The start of the requested interval (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the requested interval (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter depth: The number of levels below the path to include in the result
     - Parameter limitPerNode: The maximum number of values to return for each node of the tree (defaults to `nil`, e.g. no limit)
     - Returns: The tree with the given depth, limited to the maximum count per node, for the requested interval.
     - Note: This function is `async`, because providing the data may take some time.
       It could be retrieved over a network, from an otherwise slow database, or from other components.
     */
    public func tree(for path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) async -> SampleTree {
        await storage.tree(for: path, from: start, to: end, depth: depth, limitPerNode: limitPerNode)
    }

    /**
     Delete data from the storage.
     - Parameter path: The path of the node targeted for the delete.
     - Parameter start: The start of the interval to delete (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the interval to delete (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter depth: The number of levels to include for deletion below the given path
     - Parameter limitPerNode: The maximum number of samples to delete for each node, in sort order (`nil` deletes all matching samples)
     - Returns: A request that can be used to wait until completion
     */
    @discardableResult
    public nonisolated func delete(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any Request {
        storage.delete(path: path, from: start, to: end, depth: depth, limitPerNode: limitPerNode)
    }
}
