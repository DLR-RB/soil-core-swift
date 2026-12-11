import Foundation
import Testing
import Soil

@Suite("Loggers")
struct LoggerTests {

    @Test("Formatted messages")
    func formattedMessages() async {
        let receiver = CollectingReceiver()
        let logger: any Logger = SimpleLogger(path: ["log"], receiver: receiver, level: .trace)

        await logger.trace("%d trace", 1).wait()
        await logger.debug("%d debug", 2).wait()
        await logger.info("%d info", 3).wait()
        await logger.warning("%d warning", 4).wait()
        await logger.error("%d error", 5).wait()
        await logger.log(.info, format: "%@-%d", "a", 6).wait()

        let messages = receiver.received.map { ($0.path, $0.tree.currentValue) }
        #expect(messages.map(\.0) == [["log", "trace"], ["log", "debug"], ["log", "info"], ["log", "warning"], ["log", "error"], ["log", "info"]])
        #expect(messages.map(\.1) == ["1 trace", "2 debug", "3 info", "4 warning", "5 error", "a-6"])
    }

    @Test("Formatted messages below the level are ignored")
    func formattedMessagesBelowLevel() async {
        let receiver = CollectingReceiver()
        let logger: any Logger = SimpleLogger(path: [], receiver: receiver, level: .warning)
        await logger.info("%d", 1).wait()
        await logger.log(.debug, format: "%d", arguments: [2]).wait()
        #expect(receiver.received.isEmpty)
        #expect(await logger.logLevel() == .warning)
    }

    @Test("Child loggers with a level")
    func childWithLevel() async {
        let receiver = CollectingReceiver()
        let logger = SimpleLogger(path: ["root"], receiver: receiver, level: .error)
        let child = logger.child("child", level: .info)
        #expect(await child.logLevel() == .info)
        #expect(await logger.logLevel() == .error)

        await child.info("message").wait()
        #expect(receiver.received.first?.path == ["root", "child", "info"])
    }

    @Test("No logger ignores all messages")
    func noLogger() async {
        let logger: any Logger = NoLogger()
        #expect(await logger.logLevel() == .warning)
        await logger.setLevel(.trace).wait()
        #expect(await logger.logLevel() == .trace)
        // `nil` resets the default level
        await logger.setLevel(nil).wait()
        #expect(await logger.logLevel() == .warning)

        await logger.error("message").wait()
        await logger.error("%d", 1).wait()
        await logger.log(.info, format: "%d", arguments: [1]).wait()

        let child = logger.child("child", level: .debug)
        #expect(child is NoLogger)
        // The level is available immediately
        #expect(await child.logLevel() == .debug)
        #expect(logger.child("other") is NoLogger)
    }
}
