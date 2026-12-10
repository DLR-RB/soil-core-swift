import Foundation
import Soil

/**
 A receiver that records all received trees synchronously.
 */
final class CollectingReceiver: Receiver, @unchecked Sendable {

    private let lock = NSLock()

    private var _received: [(tree: SampleTree, path: Path)] = []

    var received: [(tree: SampleTree, path: Path)] {
        lock.withLock { _received }
    }

    func accept(_ tree: SampleTree, for path: Path) -> any Request {
        lock.withLock { _received.append((tree, path)) }
        return CompletedRequest()
    }
}
