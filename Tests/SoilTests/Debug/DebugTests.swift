import Foundation
import Testing
@testable import Soil

/// A type with an extended description, to test the default implementations
private struct Described: DebugConvertible {

    func described(indent: String) -> [String] {
        ["first", indent + "second"]
    }
}

@Suite("Debugging")
struct DebugTests {

    @Test("Separated path formatter")
    func pathFormatter() {
        #expect(SeparatedPathFormatter().string(from: ["a", "b"]) == "a.b")
        #expect(SeparatedPathFormatter(separator: "/").string(from: ["a", "b", "c"]) == "a/b/c")
        #expect(SeparatedPathFormatter().string(from: []) == "")
    }

    @Test("Extended description")
    func extendedDescription() {
        #expect(Described().extendedDescription() == "first\n  second")
        #expect(Described().extendedDescription(indent: "-") == "first\n-second")
        Described().printExtendedDescription()
    }

    @Test("Sample description")
    func sampleDescription() {
        #expect(Sample(value: .integer(1)).description == "1 (now)")
        let sample = Sample(value: .integer(1), timeIntervalSince1970: 0)
        #expect(sample.description.hasPrefix("1 ("))
        #expect(!sample.description.contains("now"))
    }

    @Test("Sample tree description")
    func treeDescription() {
        #expect(SampleTree().description == "")

        let tree = SampleTree(
            value: .integer(1),
            children: ["a": SampleTree(value: .integer(2))])
        #expect(tree.description == """
            samples:
              1 (now)
            children:
              a:
                samples:
                  2 (now)
            """)
        #expect(tree.describe(indentLevel: 1, indent: "-").first == "-samples:")
    }

    @Test("Message description")
    func messageDescription() {
        #expect(Message.request([]).description == "type: request")

        let request = Message.request(["a"], from: .init(timeIntervalSince1970: 1), to: .init(timeIntervalSince1970: 2), limit: 3, depth: 4, id: 5)
        let lines = request.description.components(separatedBy: "\n")
        #expect(lines.count == 7)
        #expect(lines.contains("path: /a"))
        #expect(lines.contains("count: 3"))
        #expect(lines.contains("depth: 4"))
        #expect(lines.contains("id: 5"))
        #expect(lines.contains { $0.hasPrefix("time: ") })
        #expect(lines.contains { $0.hasPrefix("end: ") })

        let data = Message.value(.integer(1), for: ["a"])
        #expect(data.description == """
            type: data
            path: /a
            data:
              samples:
                1 (now)
            """)
    }

    @Test("Print receiver")
    func printReceiver() async {
        let tree = SampleTree(
            value: .integer(1),
            timestamp: .init(timeIntervalSince1970: 0),
            children: ["b": SampleTree(value: .integer(2))])
        await PrintReceiver().accept(tree, for: ["a"]).wait()

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy"
        let receiver = PrintReceiver(pathFormatter: SeparatedPathFormatter(separator: "/"), dateFormat: formatter, prefix: "> ")
        await receiver.accept(tree, for: []).wait()
        #expect(PrintReceiver.defaultDateFormatter.dateStyle == .short)
    }
}

@Suite("Printing message connection")
struct PrintingMessageConnectionTests {

    @Test("Messages are forwarded in both directions")
    func forwarding() async {
        let connection = RecordingMessageConnection()
        let printing = await PrintingMessageConnection(connection: connection)
        let receiver = RecordingMessageReceiver()
        await printing.setReceiver(receiver).wait()
        #expect(await printing.getReceiver() === receiver)

        await printing.send(message: .request(["a"])).wait()
        #expect(await connection.sentMessages == [.request(["a"])])

        await connection.receive(.value(.integer(1), for: ["b"]))
        #expect(await receiver.messages == [.value(.integer(1), for: ["b"])])

        // Messages without a receiver are dropped
        await printing.setReceiver(nil).wait()
        await connection.receive(.value(.integer(2), for: ["b"]))
        #expect(await receiver.getCount() == 1)
    }

    @Test("Messages received before the receiver is set are buffered")
    func buffering() async {
        let connection = RecordingMessageConnection()
        let printing = await PrintingMessageConnection(connection: connection, pendingMessageLimit: 2)

        await connection.receive(.request(["1"]))
        await connection.receive(.request(["2"]))
        // Dropped, since the buffer is full
        await connection.receive(.request(["3"]))

        let receiver = RecordingMessageReceiver()
        await printing.setReceiver(receiver).wait()
        #expect(await receiver.messages == [.request(["1"]), .request(["2"])])
    }

    @Test("Connection state is forwarded")
    func connectionState() async {
        let connection = RecordingMessageConnection()
        let printing = await PrintingMessageConnection(connection: connection)
        #expect(await printing.isOpen())
        await printing.onClose { }
        await printing.close().wait()
    }
}
