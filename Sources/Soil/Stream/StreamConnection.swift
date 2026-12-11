
/**
 A connection to a component that transmits and receives frames.
 */
public protocol StreamConnection: Connection, StreamDistributor, Sendable {

    /**
     Send bytes to the component via the underlying transport layer.
     - Parameter bytes: The bytes to send
     - Returns: The transmission request, which can be awaited to wait for transmission.
     - Note: The returned request does not wait for message delivery, only transmission.
     */
    @discardableResult
    func send(bytes: [UInt8]) -> any Request
}

extension StreamConnection {

    /**
     Convert this stream to a frame connection using the provided framing.
     - Parameter framing: The framing to use for frames transmitted over the stream.
     - Parameter logger: The logger for encoding errors
     - Parameter pendingMessageLimit: The maximum number of frames buffered until the first receiver is set.
     Further frames are dropped. Set to `0` to disable buffering.
     - Returns: The frame connection using the framing over the stream.
     */
    public func apply(framing: any StreamFraming, logger: (any Logger)? = nil, pendingMessageLimit: Int = 100) async -> any FrameConnection {
        await DecodedStream(wrapping: self, framing: framing, logger: logger, pendingMessageLimit: pendingMessageLimit)
    }

    /**
     Convert this raw stream into a message connection using both the provided framing and encoding.

     This is a convenience that combines [`apply(framing:)`](#L25) and [`apply(encoding:)`](Sources/Soil/Framing/FrameConnection.swift#L26): first the byte stream is split into frames, then those frames are decoded into messages.
     - Parameter framing: The framing to use for frames transmitted over the stream.
     - Parameter encoding: The encoding to use for messages over the frames.
     - Parameter logger: The logger for encoding and framing errors
     - Parameter pendingMessageLimit: The maximum number of frames and messages buffered by each layer until its first receiver is set.
     Further frames and messages are dropped. Set to `0` to disable buffering.
     - Returns: The message connection using the framing and encoding over the stream.
     */
    public func apply(framing: any StreamFraming, encoding: any MessageEncoding, logger: (any Logger)? = nil, pendingMessageLimit: Int = 100) async -> any MessageConnection {
        let frames = await self.apply(framing: framing, logger: logger, pendingMessageLimit: pendingMessageLimit)
        return await frames.apply(encoding: encoding, logger: logger, pendingMessageLimit: pendingMessageLimit)
    }
}
