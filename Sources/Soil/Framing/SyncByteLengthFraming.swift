import Foundation

/**
 A frame encoding that uses sync bytes and a 2-byte length indicator to package messages in frames.

 Each frame has the layout `SYNC | LENGTH | PAYLOAD`, where `LENGTH` is the number of payload bytes as a big endian `UInt16`.
 The receiver searches the stream for the sync bytes, and resynchronizes on the next sync bytes if a frame header is invalid.
 - Note: The maximum message size is 65535 bytes, which is the largest value fitting into the 2-byte length indicator.
 */
public actor SyncByteLengthFraming {

    /// The bytes to use to identify the start of a frame
    public let syncBytes: [UInt8]

    /// The maximum number of bytes allowed for messages
    public let maxPayloadLength: Int

    /// The ring buffer to store the received bytes until complete frames are available
    private let ring: ByteRingBuffer

    /// The size of the complete header (sync bytes + 2 length bytes)
    private let headerSize: Int

    // MARK: - Init

    /**
     Create a framing processor.

     The size of the buffer will be chosen to fit two complete frames, plus 1 byte.
     - Parameter syncBytes: The sync bytes used for the frames (must not be empty)
     - Parameter maxPayloadLength: The maximum length of a message in the frame (0 < length < 65536)
     */
    public init(
        syncBytes: [UInt8] = [0xAA, 0x55],
        maxPayloadLength: Int = 65_535
    ) {
        precondition(!syncBytes.isEmpty)
        precondition(maxPayloadLength > 0)
        precondition(maxPayloadLength <= 65_535)

        self.syncBytes = syncBytes
        self.headerSize = syncBytes.count + 2
        self.maxPayloadLength = maxPayloadLength

        // Ensure that the buffer can hold two complete messages
        let ringBufferSize = (maxPayloadLength + syncBytes.count + 2) * 2 + 1
        self.ring = ByteRingBuffer(capacity: ringBufferSize, overwriteWhenFull: false)
    }

    /// The number of bytes currently in the receive buffer
    public var bufferedBytes: Int {
        ring.count
    }
}

// MARK: StreamEncoding

extension SyncByteLengthFraming: StreamFraming {

    /**
     Add framing information (sync bytes and length) to an encoded message,
     to make it suitable for transmission over a binary stream.
     - Parameter message: The encoded message
     - Returns: The encoded message with framing information added
     - Throws: `FramingError.payloadTooLarge`, if the message is longer than `maxPayloadLength`
     */
    public func encodeForStream(_ message: [UInt8]) throws -> [UInt8] {
        guard message.count <= maxPayloadLength else {
            throw FramingError.payloadTooLarge
        }

        let length = UInt16(message.count)
        let lengthData = [UInt8(length >> 8), UInt8(length & 0xFF)]
        return syncBytes + lengthData + message
    }

    /**
     Extract frames with encoded messages from binary stream data.

     The data can be provided in chunks of arbitrary size.
     Incomplete frames are buffered until the remaining bytes arrive.
     - Parameter data: The new data from the binary stream
     - Returns: The messages that could be decoded with the new input
     */
    public func processStreamBytes(_ data: [UInt8]) -> [[UInt8]] {
        var messages: [[UInt8]] = []
        var remaining = data[...]
        while !remaining.isEmpty {
            // Only insert as many bytes as fit into the buffer,
            // so that no bytes of incomplete frames are overwritten.
            // After all complete frames are extracted, the buffer contains less than one frame,
            // so that there is always free space for the next chunk.
            let chunk = remaining.prefix(ring.freeCapacity)
            ring.write(contentsOf: chunk)
            remaining = remaining.dropFirst(chunk.count)
            extractFrames(into: &messages)
        }
        return messages
    }

    /**
     Extract all complete frames from the buffer.

     Afterwards the buffer only contains the start of an incomplete frame,
     or the last bytes, if they could be the start of the sync bytes.
     - Parameter messages: The array to append the payloads of the frames to
     */
    private func extractFrames(into messages: inout [[UInt8]]) {
        while true {
            // Find sync
            guard let syncOffset = ring.findSequence(syncBytes) else {
                // No sync bytes in the buffer, discard all bytes,
                // except for the end that could be the start of the sync bytes in the next chunk
                ring.discard(ring.count - partialSyncLength())
                return
            }

            // Drop bytes before sync
            ring.discard(syncOffset)

            guard ring.count >= headerSize else {
                return
            }

            // Parse length (big endian)
            let length = Int(ring.peek(at: syncBytes.count)) << 8 | Int(ring.peek(at: syncBytes.count + 1))

            guard length <= maxPayloadLength else {
                // Not a valid frame, so search for the next sync bytes after the first byte
                ring.discard(1)
                continue
            }

            // Check that full message is present
            guard ring.count >= headerSize + length else {
                return
            }

            // Skip header and read payload
            ring.discard(headerSize)
            messages.append(ring.read(length))
        }
    }

    /**
     The length of the longest suffix of the buffer that matches the start of the sync bytes.

     These bytes must be kept, since the sync bytes may be split across multiple chunks.
     The buffer must not contain the complete sync bytes.
     */
    private func partialSyncLength() -> Int {
        var length = min(ring.count, syncBytes.count - 1)
        while length > 0 {
            let start = ring.count - length
            if (0..<length).allSatisfy({ ring.peek(at: start + $0) == syncBytes[$0] }) {
                return length
            }
            length -= 1
        }
        return 0
    }
}
