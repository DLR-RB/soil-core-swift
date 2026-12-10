import Foundation
import Soil

/// A message receiver which records all received messages
actor RecordingMessageReceiver: MessageReceiver {

    private(set) var messages: [Message] = []

    @discardableResult
    nonisolated func accept(message: Message) -> any Request {
        AsyncRequest {
            await self.record(message)
        }
    }

    private func record(_ message: Message) {
        messages.append(message)
    }

    func getCount() -> Int {
        messages.count
    }
}
