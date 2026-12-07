import Testing
import Foundation
@testable import Soil

private actor TestMessageReceiver: MessageReceiver {

    private(set) var messages: [Message] = []

    @discardableResult
    public nonisolated func accept(message: Message) -> any Request {
        AsyncRequest {
            await self.didReceive(message: message)
        }
    }

    private func didReceive(message: Message) {
        messages.append(message)
    }

    func getCount() -> Int {
        messages.count
    }
}

/// A tree with samples on several levels
private let testTree = SampleTree(
    samples: [.init(value: .string("a"), timeIntervalSince1970: 1)],
    children: [
        "b" : SampleTree(
            samples: [.init(value: .string("b"), timeIntervalSince1970: 2)],
            children: [
                "c" : SampleTree(value: .string("c"), timestamp: .init(timeIntervalSince1970: 3))
            ]
        ),
        "d" : SampleTree(value: .string("d"), timestamp: .init(timeIntervalSince1970: 4))
    ]
)

@Suite("Message Splitter")
struct MessageSplitterTests {

    @Test("Data messages without id are not split")
    func noSplitWithoutId() async throws {
        let connections = await BidirectionalConnection()
        let connection = await connections.one.apply(encoding: JsonMessageEncoding())
        let receivingConnection = await connections.two.apply(encoding: JsonMessageEncoding())
        let receiver = TestMessageReceiver()
        await receivingConnection.setReceiver(receiver).wait()

        let splitter = await DataMessageSplitter(wrapping: connection)

        await splitter.send(message: .tree(testTree, for: ["xyz"])).wait()

        let messages = await receiver.messages
        let message = try #require(messages.first)
        #expect(messages.count == 1)
        #expect(message.id == nil)
        #expect(message.count == nil)
        #expect(message.data.isEqual(to: testTree))
    }

    @Test("Split response with single samples")
    func splitResponse() async {
        let connections = await BidirectionalConnection()
        let connection = await connections.one.apply(encoding: JsonMessageEncoding())
        let receivingConnection = await connections.two.apply(encoding: JsonMessageEncoding())
        let receiver = TestMessageReceiver()
        await receivingConnection.setReceiver(receiver).wait()

        let splitter = await DataMessageSplitter(wrapping: connection)

        await splitter.send(message: .tree(testTree, for: ["xyz"], inResponseTo: 123, totalMessages: 1)).wait()

        let messages = await receiver.messages
        #expect(messages.count == 4)
        #expect(messages.allSatisfy { $0.id == 123 && $0.count == 4 && $0.data.totalNumberOfSamples == 1 })
    }

    @Test("Response split over several messages")
    func splitMultipleMessages() async {
        let connections = await BidirectionalConnection()
        let connection = await connections.one.apply(encoding: JsonMessageEncoding())
        let receivingConnection = await connections.two.apply(encoding: JsonMessageEncoding())
        let receiver = TestMessageReceiver()
        await receivingConnection.setReceiver(receiver).wait()

        let splitter = await DataMessageSplitter(wrapping: connection)

        // Send the samples of the root, the tree at B (including C), and D
        let path: Path = ["xyz"]
        await splitter.send(message: .tree(SampleTree(samples: testTree.samples), for: path, inResponseTo: 123, totalMessages: 3)).wait()
        await splitter.send(message: .tree(testTree.children["b"]!, for: path + ["b"], inResponseTo: 123, totalMessages: 3)).wait()
        #expect(await receiver.getCount() == 0, "Messages are only sent once the response is complete")
        await splitter.send(message: .tree(testTree.children["d"]!, for: path + ["d"], inResponseTo: 123, totalMessages: 3)).wait()

        let messages = await receiver.messages
        #expect(messages.count == 4)
        #expect(messages.allSatisfy { $0.id == 123 && $0.count == 4 })
    }

    @Test("Empty responses are forwarded")
    func emptyResponse() async throws {
        let connections = await BidirectionalConnection()
        let connection = await connections.one.apply(encoding: JsonMessageEncoding())
        let receivingConnection = await connections.two.apply(encoding: JsonMessageEncoding())
        let receiver = TestMessageReceiver()
        await receivingConnection.setReceiver(receiver).wait()

        let splitter = await DataMessageSplitter(wrapping: connection)

        await splitter.send(message: .samples([], for: ["xyz"], inResponseTo: 5, totalMessages: 1)).wait()

        let message = try #require(await receiver.messages.first)
        #expect(await receiver.getCount() == 1)
        #expect(message.id == 5)
        #expect(message.count == 1)
        #expect(message.path == ["xyz"])
    }

    @Test("Split responses are collected by the requester")
    func recombineResponse() async throws {
        let storage = InMemoryStorage()
        await storage.accept(testTree, for: ["xyz"]).wait()

        let connections = await BidirectionalConnection()
        // The hosting side splits its responses
        let splitter = await DataMessageSplitter(wrapping: connections.one.apply(encoding: JsonMessageEncoding()))
        let hosted = await HostedStorage(hosting: storage, through: splitter)

        // The requesting side collects the responses into a single tree
        let remote = await RemoteStorage(connection: connections.two.apply(encoding: JsonMessageEncoding()), requestTimeout: 5)

        let tree = await remote.tree(for: ["xyz"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        #expect(tree.isEqual(to: testTree))
        _ = hosted
    }
}
