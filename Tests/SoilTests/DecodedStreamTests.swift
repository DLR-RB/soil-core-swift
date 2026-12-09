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
