import Foundation
import Testing
import Soil

@Suite("Decoded stream")
struct DecodedStreamTests {

    private let sync: [UInt8] = [0xAA, 0x55]

    @Test("Bytes are processed in order without waiting")
    func processesBytesInOrder() async throws {
        let encoder = SyncByteLengthFraming(syncBytes: sync)
        let frames: [[UInt8]] = (0..<100).map { [UInt8($0), UInt8($0), UInt8($0)] }
        var bytes: [UInt8] = []
        for frame in frames {
            bytes += try await encoder.encodeForStream(frame)
        }

        let stream = SilentStream()
        let decoded = await DecodedStream(wrapping: stream, framing: SyncByteLengthFraming(syncBytes: sync))
        let receiver = RecordingFrameReceiver()
        await decoded.setReceiver(receiver).wait()

        // Pass each byte separately, without waiting for the requests
        let requests = bytes.map { decoded.accept(bytes: [$0]) }
        // Bytes are processed in order, so the last request completes last
        await requests.last?.wait()

        #expect(await receiver.frames == frames.map { Data($0) })
    }

    @Test("Pending requests complete after closing")
    func closeCompletesRequests() async throws {
        let encoder = SyncByteLengthFraming(syncBytes: sync)
        let frame = try await encoder.encodeForStream([1, 2, 3])

        let stream = SilentStream()
        let decoded = await DecodedStream(wrapping: stream, framing: SyncByteLengthFraming(syncBytes: sync))
        let receiver = RecordingFrameReceiver()
        await decoded.setReceiver(receiver).wait()

        let before = decoded.accept(bytes: frame)
        await decoded.close().wait()
        let after = decoded.accept(bytes: frame)

        // Both requests must complete, but only the bytes received before closing are processed
        await before.wait()
        await after.wait()
        #expect(await receiver.frames == [Data([1, 2, 3])])
    }

    @Test("Frames received before setting a receiver are delivered to the first receiver")
    func buffersFramesUntilReceiverIsSet() async throws {
        let frames = (0..<50).map { [UInt8($0)] }
        let decoded = await DecodedStream(wrapping: SilentStream(), framing: SyncByteLengthFraming(syncBytes: sync))
        for frame in frames {
            await decoded.accept(bytes: try await encode(frame)).wait()
        }

        let receiver = RecordingFrameReceiver()
        await decoded.setReceiver(receiver).wait()

        #expect(await receiver.frames == frames.map { Data($0) })
    }

    @Test("Frames received while delivering buffered frames stay in order")
    func ordersFramesDuringDelivery() async throws {
        let frames = (0..<100).map { [UInt8($0)] }
        let decoded = await DecodedStream(wrapping: SilentStream(), framing: SyncByteLengthFraming(syncBytes: sync))
        for frame in frames[..<50] {
            await decoded.accept(bytes: try await encode(frame)).wait()
        }

        // Set the receiver and continue receiving without waiting
        let receiver = RecordingFrameReceiver()
        let setRequest = decoded.setReceiver(receiver)
        var requests: [any Request] = []
        for frame in frames[50...] {
            requests.append(decoded.accept(bytes: try await encode(frame)))
        }
        await setRequest.wait()
        await requests.last?.wait()

        #expect(await receiver.frames == frames.map { Data($0) })
    }

    @Test("Frames exceeding the buffer limit are dropped")
    func dropsFramesBeyondLimit() async throws {
        let frames = (0..<150).map { [UInt8($0)] }
        let decoded = await DecodedStream(wrapping: SilentStream(), framing: SyncByteLengthFraming(syncBytes: sync))
        for frame in frames {
            await decoded.accept(bytes: try await encode(frame)).wait()
        }

        let receiver = RecordingFrameReceiver()
        await decoded.setReceiver(receiver).wait()

        #expect(await receiver.frames == frames.prefix(100).map { Data($0) })
    }

    @Test("Frames are not buffered after the receiver is removed")
    func noBufferingAfterRemovingReceiver() async throws {
        let decoded = await DecodedStream(wrapping: SilentStream(), framing: SyncByteLengthFraming(syncBytes: sync))
        let first = RecordingFrameReceiver()
        await decoded.setReceiver(first).wait()
        await decoded.accept(bytes: try await encode([1])).wait()

        await decoded.setReceiver(nil).wait()
        await decoded.accept(bytes: try await encode([2])).wait()

        let second = RecordingFrameReceiver()
        await decoded.setReceiver(second).wait()
        await decoded.accept(bytes: try await encode([3])).wait()

        #expect(await first.frames == [Data([1])])
        #expect(await second.frames == [Data([3])])
    }

    @Test("The buffer limit is configurable", arguments: [0, 5])
    func configurableLimit(limit: Int) async throws {
        let frames = (0..<10).map { [UInt8($0)] }
        let decoded = await DecodedStream(wrapping: SilentStream(), framing: SyncByteLengthFraming(syncBytes: sync), pendingMessageLimit: limit)
        for frame in frames {
            await decoded.accept(bytes: try await encode(frame)).wait()
        }

        let receiver = RecordingFrameReceiver()
        await decoded.setReceiver(receiver).wait()

        #expect(await receiver.frames == frames.prefix(limit).map { Data($0) })
    }

    private func encode(_ frame: [UInt8]) async throws -> [UInt8] {
        try await SyncByteLengthFraming(syncBytes: sync).encodeForStream(frame)
    }
}

@Suite("Decoded connection")
struct DecodedConnectionTests {

    @Test("Messages received before setting a receiver are delivered to the first receiver")
    func buffersMessagesUntilReceiverIsSet() async throws {
        let encoding = JsonMessageEncoding()
        let messages = (0..<10).map { Message.include(["\($0)"]) }
        let connections = await BidirectionalConnection()
        let decoded = await DecodedConnection(wrapping: connections.one, encoding: encoding)
        for message in messages {
            await decoded.accept(frame: try encoding.encode(message)).wait()
        }

        let receiver = RecordingMessageReceiver()
        await decoded.setReceiver(receiver).wait()

        #expect(await receiver.messages == messages)
    }

    @Test("Message splitter respects the configured buffer limit")
    func splitterLimit() async throws {
        let messages = (0..<10).map { Message.include(["\($0)"]) }
        let connections = await BidirectionalConnection()
        let splitter = await DataMessageSplitter(wrapping: connections.one.apply(encoding: JsonMessageEncoding()), pendingMessageLimit: 3)
        for message in messages {
            await splitter.accept(message: message).wait()
        }

        let receiver = RecordingMessageReceiver()
        await splitter.setReceiver(receiver).wait()

        #expect(await receiver.messages == Array(messages.prefix(3)))
    }

    @Test("Message splitter does not retain its receiver")
    func splitterHoldsReceiverWeakly() async throws {
        let connections = await BidirectionalConnection()
        let splitter = await DataMessageSplitter(wrapping: connections.one.apply(encoding: JsonMessageEncoding()))
        weak var weakReceiver: RecordingMessageReceiver?
        do {
            let receiver = RecordingMessageReceiver()
            weakReceiver = receiver
            await splitter.setReceiver(receiver).wait()
        }
        #expect(weakReceiver == nil)
        #expect(await splitter.getReceiver() == nil)
    }

    @Test("Message splitter delivers buffered messages to the first receiver")
    func splitterBuffersMessages() async throws {
        let messages = (0..<10).map { Message.include(["\($0)"]) }
        let connections = await BidirectionalConnection()
        let splitter = await DataMessageSplitter(wrapping: connections.one.apply(encoding: JsonMessageEncoding()))
        for message in messages {
            await splitter.accept(message: message).wait()
        }

        let receiver = RecordingMessageReceiver()
        await splitter.setReceiver(receiver).wait()

        #expect(await receiver.messages == messages)
    }
}

/// A message receiver which records all received messages
private actor RecordingMessageReceiver: MessageReceiver {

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
}

/// A stream connection which never delivers any bytes by itself
private actor SilentStream: StreamConnection {

    private weak var receiver: (any StreamReceiver)?

    @discardableResult
    nonisolated func send(bytes: [UInt8]) -> any Request {
        CompletedRequest()
    }

    @discardableResult
    nonisolated func setReceiver(_ receiver: (any StreamReceiver)?) -> any Request {
        AsyncRequest {
            await self.set(receiver: receiver)
        }
    }

    private func set(receiver: (any StreamReceiver)?) {
        self.receiver = receiver
    }

    func getReceiver() async -> (any StreamReceiver)? {
        receiver
    }

    func isOpen() async -> Bool {
        true
    }

    @discardableResult
    nonisolated func close() -> any Request {
        CompletedRequest()
    }

    func onClose(perform block: @escaping @Sendable () -> Void) async { }
}

/// A frame receiver which records all received frames
private actor RecordingFrameReceiver: FrameReceiver {

    private(set) var frames: [Data] = []

    @discardableResult
    nonisolated func accept(frame data: Data) -> any Request {
        AsyncRequest {
            await self.record(data)
        }
    }

    private func record(_ frame: Data) {
        frames.append(frame)
    }
}
