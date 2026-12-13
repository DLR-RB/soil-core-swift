/**
 Tracks the progress of the response to a request, which consists of data messages with the `id` of the request.

 The `count` of each message is the total number of messages of the response.
 A responder that can't determine the total in advance may increase it in subsequent messages.
 The largest received count is therefore used as the expected number of messages.

 A response is complete once at least as many messages were received as expected.

 Responders may also omit the count, if they can't determine it.
 If messages were received, but none contained a count, then the requester can't know if more messages follow.
 It should then wait until no further messages arrive for some time (see ``isWaitingWithUnknownCount``).
 */
struct ResponseProgress {

    /// The expected number of messages, as the largest count received so far
    private(set) var expectedMessages: Int?

    /// The number of messages received for the response
    private(set) var receivedMessages = 0

    /**
     Record a received message of the response.
     - Parameter count: The count contained in the message, if any
     */
    mutating func didReceiveMessage(count: Int?) {
        receivedMessages += 1
        guard let count else {
            // Keep the existing count, since no new one received
            return
        }
        // The count may increase, if the responder can't determine the total in advance.
        // A smaller count is ignored, since the messages may arrive in any order
        expectedMessages = max(count, expectedMessages ?? count)
    }

    /**
     Indicate if messages were received, but none of them contained a count.

     The response is then considered complete once no further messages arrive within an idle timeout.
     */
    var isWaitingWithUnknownCount: Bool {
        expectedMessages == nil && receivedMessages > 0
    }

    /// Indicate if all expected messages of the response were received
    var isComplete: Bool {
        guard let expectedMessages else {
            return false
        }
        return receivedMessages >= expectedMessages
    }
}
