
/**
 A request for data that is not completed
 */
final class DataRequest {

    /// The path contained in the request
    let path: Path

    /// The (start) time of the requested interval
    let start: Timestamp?

    /// The end time of the requested interval
    let end: Timestamp?

    /// The requested depth of the data to provide
    let depth: Int?

    /// The maximum number of samples per node
    let limit: Int?

    /**
     The tree containing the received samples while waiting for more responses

     - Note: The tree is constructed for the root path
     */
    private var tree = SampleTree()

    /// The continuation to execute when the request is completed or timed out
    let continuation: CheckedContinuation<SampleTree, Never>

    /// The timeout task to cancel if the request is completed before timing out
    private let timeout: Task<Void, Never>

    /// The number of received and expected response messages
    private var progress = ResponseProgress()

    /// The task completing the request if no further messages arrive while the expected count is unknown
    private var idleTimeout: Task<Void, Never>?

    /**
     The number of times the idle timeout was started.

     Used to ignore idle timeouts which were replaced by a later one,
     but already finished waiting before they were canceled.
     */
    private(set) var idleTimeoutGeneration = 0

    /**
     Create a request for tracking
     */
    init(path: Path,
         start: Timestamp?,
         end: Timestamp?,
         depth: Int?,
         limit: Int?,
         continuation: CheckedContinuation<SampleTree, Never>,
         timeout: Task<Void, Never>
    ) {
        self.path = path
        self.start = start
        self.end = end
        self.depth = depth
        self.limit = limit
        self.continuation = continuation
        self.timeout = timeout
    }

    /**
     Complete the request.

     This function is called regardless if the request is completed or a timeout is reached.
     The timeout task will be canceled (may already be completed), and the continuation is resumed with the available data.
     */
    func finish() {
        timeout.cancel()
        idleTimeout?.cancel()
        // Here we need get the tree for the correct path,
        // not the tree at the root
        let tree = self.tree.existingNode(for: path) ?? SampleTree()
        continuation.resume(returning: tree)
    }

    /**
     Check that the path in the response matches the request.

     For all requests the response must either:
     - Match perfectly for inclusions, exclusions and history requests
     - Be a sub-path of the request for value requests within the requested depth
     */
    private func matches(_ path: Path) -> Bool {
        // All responses for a value request must be in the requested sub-tree
        guard path.hasPrefix(self.path) else {
            return false
        }
        guard let depth else {
            // Without a depth, the only requirement is to be within the sub-tree
            return true
        }
        // With a depth, the remaining path must not be too long
        // Negative depths are treated as zero
        let remainingDepth = path.count - self.path.count
        return remainingDepth <= max(0, depth)
    }

    /**
     Update the active request, run the callback, and check if the request is completed.
     - Note: This function expects that:
       - the message is a data message
       - the component id matches the sender of the message
       - the request id matches this request.
     - Returns: `true`, if the request matched and was processed
     */
    @discardableResult
    func update(with response: Message) -> Bool {
        guard matches(response.path) else {
            // TODO: Should we still update the expected message count if the path is incorrect?
            // The misbehaving client may include this message in the count,
            // which would cause the request to not be completed.

            // Note: We could also end up here if a malicious client attempts to use a request
            // to respond with unrelated data that it's not allowed to write, in an attempt
            // to circumvent access restrictions
            return false
        }
        progress.didReceiveMessage(count: response.count)

        // Insert the requested data into the tree, and drop samples at paths and times that were not requested
        // TODO: Limit the number of samples
        let remainingDepth = depth.map { max(0, $0) - (response.path.count - path.count) }
        tree.merge(requestedPart(of: response.data, depth: remainingDepth), at: response.path)
        return true
    }

    /**
     Restrict a received tree to the requested depth and interval.
     - Parameter tree: The received tree
     - Parameter depth: The number of levels to keep below the root of the tree, `nil` for all levels
     - Returns: The tree with only the requested samples and nodes
     */
    private func requestedPart(of tree: SampleTree, depth: Int?) -> SampleTree {
        let samples = tree.samples.filter { isRequested($0.timestamp) }
        if let depth, depth <= 0 {
            return SampleTree(samples: samples)
        }
        let childDepth = depth.map { $0 - 1 }
        return SampleTree(
            samples: samples,
            children: tree.children.mapValues { requestedPart(of: $0, depth: childDepth) })
    }

    /**
     Check if a timestamp is in the requested interval.

     A missing timestamp is treated as "end of time", so it's only requested if no `end` is set.
     */
    private func isRequested(_ time: Timestamp?) -> Bool {
        guard let time else {
            return end == nil
        }
        switch (start, end) {
        case (nil, nil):
            return true
        case (nil, let end?):
            // End is inclusive
            return time <= end
        case (let start?, nil):
            // Start is exclusive
            return time > start
        case (let start?, let end?):
            if start < end {
                // "Normal" order (start is exclusive, end is inclusive)
                return time > start && time <= end
            }
            // Reverse order (start is exclusive, end is inclusive), no samples if both are equal
            return time >= end && time < start
        }
    }

    /**
     Indicate if messages of the response were received, but none of them contained a count.

     The request should then be completed once no further messages arrive within an idle timeout.
     */
    var isWaitingWithUnknownCount: Bool {
        progress.isWaitingWithUnknownCount
    }

    /**
     Replace the idle timeout of the request.

     The previous idle timeout is canceled.
     - Parameter makeTask: A closure creating the new timeout task, which receives the generation of the timeout.
     */
    func restartIdleTimeout(_ makeTask: (_ generation: Int) -> Task<Void, Never>) {
        idleTimeout?.cancel()
        idleTimeoutGeneration += 1
        idleTimeout = makeTask(idleTimeoutGeneration)
    }

    /**
     Cancel the idle timeout, e.g. once the expected number of messages is known.
     */
    func cancelIdleTimeout() {
        idleTimeout?.cancel()
        idleTimeout = nil
        idleTimeoutGeneration += 1
    }

    /**
     Indicate if the request is completed

     The request is assumed completed if the number of received messages reaches the largest count stated in the messages.
     */
    var hasReceivedAllExpectedMessages: Bool {
        progress.isComplete
    }
}
