import Foundation

/**
 A type that can receive messages.
 */
public protocol FrameReceiver: AnyObject, Sendable {

    /**
     Process a received message.

     Each call to this function contains exactly the bytes of one frame.
     - Parameter data: The frame to process
     - Note: Frames may be processed concurrently, in any order.
     Callers that need frames to be processed in order must wait for each returned request before passing the next frame.
     */
    @discardableResult
    func accept(frame data: Data) -> any Request
}