import Foundation

/**
 A buffer for incoming items which arrive before a receiver is set.

 Transport components register with the layer below during initialization,
 while their own receiver is usually set afterwards.
 The buffer holds the items received in between, so that they can be delivered to the first receiver.

 Buffering ends once the first receiver is set and all buffered items are delivered.
 Afterwards, items without a receiver are dropped,
 since removing a receiver indicates that the items are no longer needed.
 */
struct ReceiverBuffer<Element> {

    private enum State {
        /// No receiver was set yet
        case waiting
        /// The buffered items are being delivered to the first receiver
        case delivering
        /// The buffered items were delivered, new items are forwarded directly
        case forwarding
    }

    /// The maximum number of buffered items
    let limit: Int

    /// The buffered items, in the order of arrival
    private var items: [Element] = []

    private var state: State = .waiting

    /// The number of items dropped because the buffer was full
    private(set) var droppedCount = 0

    /**
     Create a buffer.
     - Parameter limit: The maximum number of buffered items
     */
    init(limit: Int) {
        self.limit = max(0, limit)
    }

    /**
     Indicates that new items must be buffered instead of being forwarded.

     This is also the case while buffered items are delivered, so that new items are delivered after them.
     */
    var isBuffering: Bool {
        state != .forwarding
    }

    /**
     Buffer an item.
     - Parameter item: The item to buffer
     - Returns: `false`, if the buffer is full and the item was dropped
     */
    mutating func append(_ item: Element) -> Bool {
        guard items.count < limit else {
            droppedCount += 1
            return false
        }
        items.append(item)
        return true
    }

    /**
     Start delivering the buffered items.
     - Returns: `true`, if the caller should deliver the items using ``next()``,
     `false` if the items are already delivered by another caller, or delivery has already finished.
     */
    mutating func beginDelivery() -> Bool {
        guard state == .waiting else {
            return false
        }
        state = .delivering
        return true
    }

    /**
     Get the next item to deliver.

     Buffering ends when all items are delivered.
     - Returns: The oldest buffered item, or `nil` if the buffer is empty.
     */
    mutating func next() -> Element? {
        guard !items.isEmpty else {
            state = .forwarding
            return nil
        }
        return items.removeFirst()
    }

    /**
     Drop all buffered items, and end buffering.
     */
    mutating func discardAll() {
        items.removeAll()
        state = .forwarding
    }
}
