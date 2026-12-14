import Foundation

/**
 Run a blocking operation without blocking the threads of Swift concurrency.
 */
func offload<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(with: Result { try operation() })
        }
    }
}

/**
 Run an async operation and block the current thread until it completes.

 - Warning: Only call this from dedicated threads, never from Swift concurrency.
 */
func blockingWait<T: Sendable>(_ operation: @escaping @Sendable () async -> T) -> T {
    let box = ResultBox<T>()
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        box.value = await operation()
        semaphore.signal()
    }
    semaphore.wait()
    return box.value!
}

/// The semaphore of `blockingWait` synchronizes the access to the value
private final class ResultBox<T>: @unchecked Sendable {
    var value: T?
}
