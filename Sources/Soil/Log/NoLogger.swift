

/**
 A fake logger that simply ignores all messages.

 This logger class can be used when a logger is required, but no actual logging should be performed.
 It is also used occassionally internally within the library.

 The log level can be set and retrieved on each instance, but the value has no effect.
 */
public actor NoLogger: Logger {

    /// The internal level, just to allow setting and getting the level.
    private var level: LogLevel = .warning

    /// Create a logger that ignores all messages
    public init() { }

    /// Create a logger with an initial level
    private init(level: LogLevel) {
        self.level = level
    }

    /**
     Set the filtering level for this logger.

     If `nil` is provided as the level, then the logger may use the default level,
     or use the level of a parent node.
     - Parameter level: The log level to use
     - Returns: A request to wait for the application of the level
     */
    public nonisolated func setLevel(_ level: LogLevel?) -> any Request {
        // Nothing to do, all messages ignored anyway
        AsyncRequest {
            await self.setLevelInternal(level)
        }
    }

    private func setLevelInternal(_ level: LogLevel?) {
        self.level = level ?? .warning
    }

    /**
     Get the current log level of this logger
     */
    public func logLevel() async -> LogLevel {
        return level
    }

    /**
     Log a formatted string at the given level.

     Messages below the logger's level are ignored.

     - Parameter level: The log level of the message
     - Parameter message: The log message
     */
    public nonisolated func log(_ level: LogLevel, _ message: String) -> any Request {
        // All logs are simply ignored
        CompletedRequest()
    }

    /**
     Creates a child logger under this logger.

     - Parameter component: The subcomponent name
     - Returns: A new ``NoLogger`` instance representing the child
     */
    public nonisolated func child(_ component: String) -> any Logger {
        NoLogger()
    }

    /**
     Creates a child logger under this logger.

     The level is applied directly when the child is created.
     - Parameter component: The subcomponent name
     - Parameter level: The log level to set for the child
     - Returns: A new ``NoLogger`` instance representing the child
     */
    public nonisolated func child(_ component: String, level: LogLevel) -> any Logger {
        NoLogger(level: level)
    }
}
