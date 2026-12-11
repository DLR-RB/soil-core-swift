
/**
 A type that can receive bytes from a binary stream for processing
 */
public protocol StreamReceiver: AnyObject, Sendable {

    /**
     Process received bytes from the stream.

     Each call to this function can contain an arbitrary number of bytes.
     - Parameter bytes: The received bytes to process
     - Note: Since the bytes form a continuous stream, implementations must process them in the order of the calls,
     even if the caller doesn't wait for the returned requests.
     */
    @discardableResult
    func accept(bytes: [UInt8]) -> any Request
}
