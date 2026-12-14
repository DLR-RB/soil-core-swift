import Foundation

/**
 The timestamp of a value

 ### Precision

 SOIL requires that the timestamps of a component survive an encoding round trip,
 so that queries can be continued from the last received sample.
 `Date` stores the time relative to 2001, so converting to and from the seconds since 1970 (as done by the encodings)
 may change the last bits of a timestamp.
 Timestamps created by this implementation (`Timestamp.current()`) and decoded timestamps are therefore rounded to whole microseconds,
 which recovers the exact timestamp after an encoding round trip (for dates before the year 2106).
 */
public typealias Timestamp = Date

extension Timestamp {

    /// The current time, rounded to whole microseconds
    public static func current() -> Timestamp {
        .init(roundingSecondsSince1970: Date().timeIntervalSince1970)
    }

    /**
     Create a timestamp from the seconds since 1970, rounded to whole microseconds.

     This initializer should be used when decoding timestamps,
     so that the timestamps of this component are recovered exactly after an encoding round trip.
     - Parameter seconds: The seconds since January 1st, 1970 (UTC)
     */
    public init(roundingSecondsSince1970 seconds: Double) {
        let microseconds = (seconds * 1_000_000).rounded()
        // Very large values overflow, and have no fraction to round
        self.init(timeIntervalSince1970: microseconds.isFinite ? microseconds / 1_000_000 : seconds)
    }
}

extension Optional where Wrapped == Timestamp {

    /**
     Compare two optional timestamps, allowing for a small difference.
     - Parameter other: The timestamp to compare to
     - Parameter tolerance: The maximum allowed difference between the timestamps (in seconds)
     - Returns: `true`, if both timestamps are `nil`, or if both are set and within the tolerance
     */
    func isEqual(to other: Timestamp?, tolerance: TimeInterval) -> Bool {
        guard let self else {
            return other == nil
        }
        guard let other else {
            return false
        }
        return abs(self.distance(to: other)) <= tolerance
    }
}
