import Foundation

/**
 Apply framing to a binary stream connection to create a frame connection.
 */
public actor DecodedStream {

    /// The framing to apply to the stream
    private let framing: any StreamFraming

    /// The binary stream over which data is exchanged
    private let stream: StreamConnection

    /// The receiver getting decoded messages
    private weak var receiver: (any FrameReceiver)?

    /// The frames received before the first receiver was set
    private var pending: ReceiverBuffer<Data>

    /// The logger to receive encoding errors
    private var log: (any Logger)?

    /// The queue of received byte chunks, processed in order by a single consumer task
    private let incoming: AsyncStream<ReceivedBytes>.Continuation

    /**
     Wrap a binary stream with framing.
     - Parameter stream: The binary stream to apply the framing to
     - Parameter framing: The framing used for the stream
     - Parameter logger: The logger for encoding errors
     - Parameter pendingMessageLimit: The maximum number of frames buffered until the first receiver is set.
     Further frames are dropped. Set to `0` to disable buffering.
     */
    public init(wrapping stream: any StreamConnection, framing: any StreamFraming, logger: (any Logger)? = nil, pendingMessageLimit: Int = 100) async {
        self.framing = framing
        self.stream = stream
        self.log = logger
        self.pending = ReceiverBuffer(limit: pendingMessageLimit)

        let (chunks, incoming) = AsyncStream.makeStream(of: ReceivedBytes.self)
        self.incoming = incoming

        // Process the chunks sequentially, since the framing requires the bytes in order.
        // The task only weakly references the actor, and ends when the queue is finished.
        Task { [weak self] in
            for await chunk in chunks {
                guard let self else { return }
                await self.didReceive(bytes: chunk.bytes)
            }
        }

        await stream.setReceiver(self).wait()
    }

    deinit {
        incoming.finish()
    }

    /**
     Send a message (actor-isolated) over the connection.

     Attempts to encode the message using the encoding layer, and forwards it over the data connection.
     - Parameter message: The message to transmit
     */
    private func send(_ message: Data) async {
        let bytes: [UInt8]
        do {
            bytes = try await framing.encodeForStream(Array(message))
        } catch {
            log?.error("Failed to decode from stream: \(error)")
            return
        }
        await stream.send(bytes: bytes).wait()
    }
}

extension DecodedStream: StreamReceiver {

     /**
     Process received bytes from the stream.

     Each call to this function can contain an arbitrary number of bytes.
     The bytes are processed in the order of the calls, even if the returned requests are not awaited.
     - Parameter bytes: The received bytes to process
     - Returns: A request which completes once the bytes are processed and the contained frames are delivered,
     or buffered if no receiver was set yet.
     */
    @discardableResult
    public nonisolated func accept(bytes: [UInt8]) -> any Request {
        let (processed, completion) = AsyncStream.makeStream(of: Void.self)
        // Enqueue synchronously to preserve the call order
        incoming.yield(ReceivedBytes(bytes: bytes, completion: completion))
        return AsyncRequest {
            for await _ in processed { }
        }
    }

    private func didReceive(bytes: [UInt8]) async {
        let messages = await framing.processStreamBytes(bytes)
        for message in messages {
            await deliver(frame: Data(message))
        }
    }

    /**
     Forward a frame to the receiver, or buffer it until the first receiver is set.
     */
    private func deliver(frame: Data) async {
        if pending.isBuffering {
            if !pending.append(frame), pending.droppedCount == 1 {
                log?.warning("No receiver set and buffer full, dropping frames")
            }
            return
        }
        guard let receiver else {
            return
        }
        await receiver.accept(frame: frame).wait()
    }

    /**
     Deliver the frames received before the first receiver was set.

     Frames arriving during delivery are buffered as well, so that all frames are delivered in order.
     */
    private func deliverPendingFrames() async {
        if pending.droppedCount > 0 {
            log?.warning("Dropped \(pending.droppedCount) frames received before the receiver was set")
        }
        while let frame = pending.next() {
            guard let receiver else {
                // Receiver was removed during delivery
                pending.discardAll()
                return
            }
            await receiver.accept(frame: frame).wait()
        }
    }
}

extension DecodedStream: FrameConnection {

    /**
     Send a message to the component via the underlying transport layer.
     - Parameter message: The message to send
     - Returns: The transmission request, which can be awaited to wait for transmission.
     - Note: The returned request does not wait for message delivery, only transmission.
     */
    @discardableResult
    public nonisolated func send(message: Data) -> any Request {
        AsyncRequest {
            await self.send(message)
        }
    }
}

extension DecodedStream: FrameDistributor {

    /**
     Set the receiver for messages produced by this connection.

     Frames received before the first receiver is set are buffered (up to a limit),
     and delivered to the first receiver.
     - Parameter receiver: The receiver of the messages coming in over this connection.
     - Returns: A request which completes once the receiver is set, and any buffered frames are delivered.
     */
    @discardableResult
    public nonisolated func setReceiver(_ receiver: (any FrameReceiver)?) -> any Request {
        AsyncRequest {
            await self.set(receiver: receiver)
        }
    }

    private func set(receiver: (any FrameReceiver)?) async {
        self.receiver = receiver
        guard receiver != nil, pending.beginDelivery() else {
            return
        }
        await deliverPendingFrames()
    }

    public func getReceiver() async -> (any FrameReceiver)? {
        receiver
    }
}

extension DecodedStream: Connection {

    public func isOpen() async -> Bool {
        await stream.isOpen()
    }

    @discardableResult
    public nonisolated func close() -> any Request {
        // Process the already received bytes, but ignore any further bytes
        incoming.finish()
        return stream.close()
    }

    public func onClose(perform block: @escaping @Sendable () -> Void) async {
        await stream.onClose(perform: block)
    }
}

/**
 A chunk of bytes received from the stream, waiting to be processed.

 The completion is signaled when the chunk is released, which happens after processing,
 or when the chunk is dropped because the connection was closed or deallocated.
 This ensures that requests waiting for the chunk always complete.
 */
private final class ReceivedBytes: Sendable {

    /// The received bytes
    let bytes: [UInt8]

    /// The continuation to finish when the chunk was handled
    private let completion: AsyncStream<Void>.Continuation

    init(bytes: [UInt8], completion: AsyncStream<Void>.Continuation) {
        self.bytes = bytes
        self.completion = completion
    }

    deinit {
        completion.finish()
    }
}
