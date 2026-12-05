import Foundation
import Soil
import SoilFileStorage
import Testing

@Suite("File storage segments")
struct FileStorageSegmentTests {

    /// A base time which is exactly representable in both formats
    private let base = Date(timeIntervalSince1970: 1764240000)

    private func time(_ offset: Double) -> Timestamp {
        base.addingTimeInterval(offset)
    }

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("FileStorageSegmentTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func removeDirectory(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func fileNames(in url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }

    private func fileSize(_ url: URL) throws -> Int {
        try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
    }

    /// Remove empty nodes, since `InMemorySynchronousStorage` keeps some empty nodes after deletion, while `FileStorage` removes them
    private func pruned(_ tree: any SampleTree) -> ImmutableSampleTree {
        ImmutableSampleTree(
            samples: tree.samples,
            children: tree.children.filter { !$0.value.isEmpty }.mapValues { pruned($0) as any SampleTree }
        )
    }

    // MARK: Layout

    @Test("Appending starts new segments")
    func appendLayout() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let logger = RecordingLogger()
        // Each binary sample of an integer < 64 has 14 bytes
        let storage = FileStorage(directory: directory, maximumFileSize: 30, logger: logger)
        for index in 0..<5 {
            storage.accept(.integer(index), at: time(Double(index) + 0.25))
        }
        #expect(try fileNames(in: directory) == ["samples-1764240002.250.bin", "samples-1764240004.250.bin", "samples.bin"])
        for name in try fileNames(in: directory) {
            #expect(try fileSize(directory.appendingPathComponent(name)) <= 30)
        }
        #expect(storage.samples(for: []).map(\.value) == (0..<5).map { .integer($0) })
        #expect(FileStorage(directory: directory, maximumFileSize: 30).samples(for: []).map(\.value) == (0..<5).map { .integer($0) })
        #expect(logger.errors.isEmpty)
    }

    @Test("Samples within the same millisecond are not split")
    func sameMillisecond() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let storage = FileStorage(directory: directory, maximumFileSize: 30)
        for index in 0..<5 {
            storage.accept(.integer(index), at: time(Double(index) / 10000))
        }
        // Out-of-order insertion, which rewrites the segment
        storage.accept(.integer(-1), at: time(0.00005))
        #expect(try fileNames(in: directory) == ["samples.bin"])
        #expect(storage.samples(for: []).map(\.value) == [0, -1, 1, 2, 3, 4].map { .integer($0) })
    }

    @Test("Inserting older samples splits segments")
    func insertSplits() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let logger = RecordingLogger()
        let storage = FileStorage(directory: directory, maximumFileSize: 100, logger: logger)
        // Insert in descending order, so that each sample is inserted into the first segment
        for index in (0..<50).reversed() {
            storage.accept(.integer(index), at: time(Double(index)))
        }
        let names = try fileNames(in: directory)
        #expect(names.count > 7)
        for name in names {
            #expect(try fileSize(directory.appendingPathComponent(name)) <= 100 + 14)
        }
        #expect(storage.samples(for: []).map(\.value) == (0..<50).map { .integer($0) })
        #expect(logger.errors.isEmpty)
    }

    @Test("Maximum file size can be changed")
    func changeMaximumSize() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let unlimited = FileStorage(directory: directory, maximumFileSize: nil)
        for index in 0..<50 {
            unlimited.accept(.integer(index), at: time(Double(index)))
        }
        #expect(try fileNames(in: directory) == ["samples.bin"])
        // Rewriting the file with a limit splits it
        let limited = FileStorage(directory: directory, maximumFileSize: 100)
        limited.accept(.integer(-1), at: time(-1))
        #expect(try fileNames(in: directory).count > 7)
        #expect(limited.samples(for: []).map(\.value) == (-1..<50).map { .integer($0) })
        // Segments are also read without limit
        #expect(FileStorage(directory: directory, maximumFileSize: nil).samples(for: []).count == 51)
    }

    // MARK: Efficiency

    /// Create a storage with three segments, and corrupt the middle one
    private func makeCorruptedStorage(in directory: URL, logger: RecordingLogger) throws -> FileStorage {
        let storage = FileStorage(directory: directory, maximumFileSize: 30, logger: logger)
        for index in 0..<6 {
            storage.accept(.integer(index), at: time(Double(index)))
        }
        try Data([0xFF]).write(to: directory.appendingPathComponent("samples-1764240002.000.bin"))
        // Reopen, so that no state is cached
        return FileStorage(directory: directory, maximumFileSize: 30, logger: logger)
    }

    @Test("Only required segments are read")
    func readsOnlyRequiredSegments() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let logger = RecordingLogger()
        let storage = try makeCorruptedStorage(in: directory, logger: logger)
        #expect(storage.value(for: []) == .integer(5))
        // The segment starting at 2 s may contain samples up to 4 s, so it can only be skipped for later intervals
        #expect(storage.samples(for: [], after: time(4)).map(\.value) == [.integer(5)])
        #expect(storage.samples(for: [], upTo: time(1)).map(\.value) == [.integer(0), .integer(1)])
        #expect(logger.errors.isEmpty)
        // Reading all samples skips the corrupted segment
        #expect(storage.samples(for: []).map(\.value) == [0, 1, 4, 5].map { .integer($0) })
        #expect(logger.errors.count == 1)
    }

    @Test("Covered segments are deleted without reading")
    func deletesCoveredSegments() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let logger = RecordingLogger()
        let storage = try makeCorruptedStorage(in: directory, logger: logger)
        storage.delete(path: [], from: time(0.5), to: time(4), depth: nil)
        #expect(logger.errors.isEmpty)
        #expect(try fileNames(in: directory) == ["samples-1764240004.000.bin", "samples.bin"])
        #expect(storage.samples(for: []).map(\.value) == [0, 5].map { .integer($0) })
        // Inserting samples before the first remaining segment recreates the first segment
        storage.delete(path: [], from: nil, to: time(0), depth: nil)
        storage.accept(.integer(-1), at: time(-1))
        #expect(storage.samples(for: []).map(\.value) == [-1, 5].map { .integer($0) })
        #expect(logger.errors.isEmpty)
    }

    // MARK: Randomized comparison

    @Test("Random operations match InMemorySynchronousStorage", arguments: [
        (BinarySampleFileFormat() as any SampleFileFormat, 1 as Int?, 1 as UInt64),
        (BinarySampleFileFormat(), 40, 2),
        (BinarySampleFileFormat(), 200, 3),
        (BinarySampleFileFormat(), nil, 4),
        (TextSampleFileFormat(), 60, 5),
        (TextSampleFileFormat(), 300, 6),
    ])
    func randomOperations(format: any SampleFileFormat, maximumFileSize: Int?, seed: UInt64) throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let logger = RecordingLogger()
        var storage = FileStorage(directory: directory, format: format, maximumFileSize: maximumFileSize, logger: logger)
        let reference = InMemorySynchronousStorage()
        var random = SeededGenerator(seed: seed)
        let paths: [Path] = [[], ["a"], ["a", "b"], ["c"]]

        /// A random time, using multiples of 1/8 s, so that equal timestamps are common
        func randomTime() -> Timestamp {
            time(Double(Int.random(in: 0..<400, using: &random)) / 8)
        }

        func randomBound() -> Timestamp? {
            Bool.random(using: &random) ? nil : randomTime()
        }

        var newest: Double = 0
        for step in 0..<400 {
            let path = paths.randomElement(using: &random)!
            switch Int.random(in: 0..<10, using: &random) {
            case 0..<4:
                // Append recent samples
                newest += Double(Int.random(in: 0..<3, using: &random)) / 8
                let samples = (0..<Int.random(in: 1...3, using: &random)).map {
                    Sample(value: .integer(step * 10 + $0), timestamp: time(newest))
                }
                storage.accept(ImmutableSampleTree(samples: samples), for: path)
                reference.accept(ImmutableSampleTree(samples: samples), for: path)
            case 4..<7:
                // Insert samples at random times, possibly unsorted
                let samples = (0..<Int.random(in: 1...4, using: &random)).map {
                    Sample(value: .string("\(step)-\($0)"), timestamp: randomTime())
                }
                storage.accept(ImmutableSampleTree(samples: samples), for: path)
                reference.accept(ImmutableSampleTree(samples: samples), for: path)
            case 7:
                let (start, end, depth) = (randomBound(), randomBound(), [nil, 0, 1].randomElement(using: &random)!)
                let limit = [nil, nil, 0, 1, 3].randomElement(using: &random)!
                storage.delete(path: path, from: start, to: end, depth: depth, limitPerNode: limit)
                reference.delete(path: path, from: start, to: end, depth: depth, limitPerNode: limit)
            case 8:
                // Reopen the storage, so that cached state is discarded
                storage = FileStorage(directory: directory, format: format, maximumFileSize: maximumFileSize, logger: logger)
            default:
                break
            }
            // Compare a random query
            let (start, end) = (randomBound(), randomBound())
            let limit = [nil, 1, 2, 5].randomElement(using: &random)!
            let expected = pruned(reference.tree(for: path, from: start, to: end, depth: nil, limitPerNode: limit))
            let result = pruned(storage.tree(for: path, from: start, to: end, depth: nil, limitPerNode: limit))
            #expect(result.isEqual(to: expected), "Step \(step): \(path) \(String(describing: start)) \(String(describing: end)) \(String(describing: limit))\n\(result)\n!=\n\(expected)")
            guard result.isEqual(to: expected) else {
                return
            }
        }
        #expect(logger.errors.isEmpty, "\(logger.errors)")
    }
}

// MARK: - Helpers

/// A logger which records all error messages
private final class RecordingLogger: Logger, @unchecked Sendable {

    private let lock = NSLock()

    private var messages: [String] = []

    var errors: [String] {
        lock.withLock { messages }
    }

    func setLevel(_ level: LogLevel?) -> any Request {
        CompletedRequest()
    }

    func logLevel() async -> LogLevel {
        .trace
    }

    func log(_ level: LogLevel, _ message: String) -> any Request {
        if level == .error {
            lock.withLock { messages.append(message) }
        }
        return CompletedRequest()
    }

    func child(_ component: String) -> any Logger {
        self
    }
}

/// A deterministic random number generator (SplitMix64)
private struct SeededGenerator: RandomNumberGenerator {

    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        return value ^ (value >> 31)
    }
}
