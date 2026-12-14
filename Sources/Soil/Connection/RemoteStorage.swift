import Foundation

/**
 Encapsulate a remote component that provides storage to treat it like a local storage.

 ### Responses

 Requests are completed once all messages of the response are received, as indicated by their `count`.
 If the messages of a response contain no `count`, then the request is completed once no further messages
 arrive within the idle timeout.
 In any case, the request is completed after the request timeout with the data received so far.
 */
public actor RemoteStorage {

    /// The connection to the remote
    public let connection: any MessageConnection

    /// The object managing active requests
    private let requests: RemoteDataRequests

    /// The number of seconds until a request times out
    private let requestTimeout: TimeInterval

    /// The number of seconds to wait for further messages of a response without a count
    private let idleTimeout: TimeInterval

    /**
     Connect to a remote storage.
     - Parameter connection: The connection to the storage.
     - Parameter requestTimeout: The number of seconds to wait for each request
     - Parameter idleTimeout: The number of seconds to wait for further messages of a response,
       if the received messages contain no `count`. Choose a larger value for connections with a high latency.
     */
    public init(connection: any MessageConnection, requestTimeout: TimeInterval = 30.0, idleTimeout: TimeInterval = 1.0) async {
        await self.init(connection: connection, requestTimeout: requestTimeout, idleTimeout: idleTimeout, receivingFromConnection: true)
    }

    /**
     Connect to a remote storage.
     - Parameter connection: The connection to the storage.
     - Parameter requestTimeout: The number of seconds to wait for each request
     - Parameter idleTimeout: The number of seconds to wait for further messages of a response without a `count`
     - Parameter receivingFromConnection: Set to `false` if the messages of the connection are delivered by another receiver.
       This prevents intermediate receivers being set on the connection,
       which would receive messages held by the connection (e.g. for ``RemoteObservableStorage``).
     */
    init(connection: any MessageConnection, requestTimeout: TimeInterval = 30.0, idleTimeout: TimeInterval = 1.0, receivingFromConnection: Bool) async {
        self.connection = connection
        self.requests = .init()
        self.requestTimeout = requestTimeout
        self.idleTimeout = idleTimeout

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

    /**
     Create a task that times out after a given interval.
     - Parameter seconds: The number of seconds to wait before the timeout function is called.
     - Parameter id: The id of the request that timed out
     - Note: The `reachedTimeout()` function is called with the provided id when the task reaches its timeout
     */
    private func startRequestTimeout(seconds: Double, id: Int) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))

            guard !Task.isCancelled, let self else {
                return
            }
            await self.reachedTimeout(forRequest: id)
        }
    }

    /**
     Create a task that completes a request if no further messages arrive.
     - Parameter id: The id of the request
     - Parameter generation: The generation of the idle timeout, to ignore timeouts which were replaced
     */
    private func startIdleTimeout(id: Int, generation: Int) -> Task<Void, Never> {
        let seconds = idleTimeout
        return Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))

            guard !Task.isCancelled, let self else {
                return
            }
            await self.reachedIdleTimeout(forRequest: id, generation: generation)
        }
    }

    /**
     Callback function executed when no further messages of a response without a count arrived.
     - Parameter id: The request to complete
     - Parameter generation: The generation of the idle timeout
     */
    private func reachedIdleTimeout(forRequest id: Int, generation: Int) {
        requests.reachedIdleTimeout(request: id, generation: generation)
    }

    /**
     Callback function executed when a timeout for a request is reached.
     - Parameter id: The request that timed out
     */
    private func reachedTimeout(forRequest id: Int) {
        requests.cancel(request: id)
    }

    /**
     Actor-isolated function to get a tree from the remote storage.

     Sends a data request, and waits for all responses.
     All samples are returned when the request completes or times out.
     */
    private func tree(for path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limit: Int?) async -> SampleTree {
        let id = requests.nextId()
        // Send the request message to the remote
        // If it's not delivered, then the timeout will be triggered
        send(.request(path, from: start, to: end, limit: limit, depth: depth, id: id))

        let timeoutTask = startRequestTimeout(seconds: requestTimeout, id: id)
        // Store the request and wait for the data (with a timeout)
        return await withCheckedContinuation { continuation in
            let request = DataRequest(
                path: path,
                start: start,
                end: end,
                depth: depth,
                limit: limit,
                continuation: continuation,
                timeout: timeoutTask)
            requests.add(request, for: id)
        }
    }
}

// MARK: Message receiver

extension RemoteStorage: MessageReceiver {

    /**
     Callback to receive messages from the remote component.
     - Parameter message: The message received over the connection
     - Note: This function is called automatically by the connection, and should not be called manually.
     */
    @discardableResult
    public nonisolated func accept(message: Message) -> any Request {
        switch message.type {
        case .data:
            // Pass the request to the handler, which checks if the message
            // matches an active request
            AsyncRequest {
                await self.didReceive(data: message)
            }
        case .request, .deletionRequest, .subscriptionInclusion, .subscriptionDeletion, .subscriptionExclusion:
            CompletedRequest()
        }
    }

    private func didReceive(data: Message) {
        guard let request = requests.didReceive(data), let id = data.id else {
            // Not part of a response, or the request is completed
            return
        }
        guard request.isWaitingWithUnknownCount else {
            // The expected number of messages is known, so the request completes with the last message
            request.cancelIdleTimeout()
            return
        }
        // Without a count, the request completes once no further messages arrive
        request.restartIdleTimeout { generation in
            startIdleTimeout(id: id, generation: generation)
        }
    }
}

// MARK: Storage

extension RemoteStorage: Storage {

    /**
     Receive a tree for a path.

     This is the singular function to inject data into a component.

     The provided tree can contain multiple values for each node, and be of arbitrary depth.

     Components may choose to ignore parts of the tree due to access rights or other reasons.
     - Parameter tree: The tree to store.
     - Parameter path: The path of the root node of the provided tree
     - Note: This function is not marked `async`, because it is viewed as a request to store data.
       The data does not actually need to be stored when the function returns, and should return as fast as possible.
     */
    @discardableResult
    public nonisolated func accept(_ tree: SampleTree, for path: Path) -> any Request {
        connection.accept(tree, for: path)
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
        await tree(for: path, from: start, to: end, depth: depth, limit: limitPerNode)
    }

    /**
     Delete data from the storage.
     - Parameter path: The path of the node targeted for the delete.
     - Parameter start: The start of the interval to delete (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the interval to delete (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter depth: The number of levels to include for deletion below the given path
     - Parameter limitPerNode: The maximum number of samples to delete for each node, in sort order (`nil` deletes all matching samples)
     - Returns: A request that completes once the deletion message is sent, not when the data is deleted by the remote
     */
    @discardableResult
    public nonisolated func delete(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any Request {
        // SOIL has no acknowledgements, so the request completes once the message is sent
        let message = Message.delete(path, from: start, to: end, depth: depth, limit: limitPerNode)
        return connection.send(message: message)
    }
}