
/**
 A request describes an ongoing operation,
 which can be waited for.

 Requests are used to query data from receivers, to establish subscriptions, or schedule data deletion.

 ### Execution order

 The execution order of requests is not guaranteed.
 Requests created one after another (e.g. storing data and then deleting it, or including and then excluding a path)
 may be executed in a different order, unless each request is awaited before the next one is created:

 ```swift
 await storage.accept(.integer(1), for: ["a"]).wait()
 await storage.delete(path: ["a"], from: nil, to: nil, depth: nil).wait()
 ```

 The same applies to messages received over connections, which are processed concurrently,
 and which may already arrive in a different order (see the SOIL documentation on message order).
 */
public protocol Request: Sendable {

    /**
     Wait for the request to complete.

     The request will be performed in the background even if wait is not called.
     If the request is already completed, then wait will return immediatelly.
     */
    func wait() async
}