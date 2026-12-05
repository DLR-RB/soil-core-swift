import Foundation
import Soil
import SoilFileStorage
import Testing

@Suite("File storage")
struct FileStorageTests {

    private let base = Date(timeIntervalSince1970: 1000)

    /// The formats to test
    private static let formats: [any SampleFileFormat] = [
        BinarySampleFileFormat(),
        TextSampleFileFormat(),
        BinarySampleFileFormat(valueEncoding: JSONValueEncoding()),
        TextSampleFileFormat(valueEncoding: CompactJSONValueEncoding()),
    ]

    /// The text format converts timestamps to seconds since 1970, which is not exact
    private let tolerance: TimeInterval = 1e-6

    private func time(_ offset: Double) -> Timestamp {
        base.addingTimeInterval(offset)
    }

    /// Create a new, unique directory for a test
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("FileStorageTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func removeDirectory(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Fill both storages with the same data
    private func makeStorages(in directory: URL, format: any SampleFileFormat) -> (FileStorage, InMemorySynchronousStorage) {
        let storage = FileStorage(directory: directory, format: format)
        let reference = InMemorySynchronousStorage()
        let tree = ImmutableSampleTree(
            samples: (1...5).map { Sample(value: .integer($0), timestamp: time(Double($0))) },
            children: [
                "a": ImmutableSampleTree(
                    samples: [Sample(value: .string("x"), timestamp: time(2)), Sample(value: .string("y"), timestamp: time(4))],
                    children: ["b": ImmutableSampleTree(sample: Sample(value: .integer(9), timestamp: time(3)))]
                )
            ]
        )
        storage.accept(tree, for: ["root"])
        reference.accept(tree, for: ["root"])
        return (storage, reference)
    }

    @Test("Same results as InMemorySynchronousStorage", arguments: Self.formats, [
        (nil, nil, nil, nil),
        (nil, nil, nil, 2),
        (nil, 3.0, 0, 1),
        (nil, 3.5, nil, 2),
        (1.0, nil, nil, 2),
        (1.0, 4.0, 1, nil),
        (4.0, 1.0, nil, 2),
        (2.0, 2.0, nil, nil),
    ] as [(Double?, Double?, Int?, Int?)])
    func sameResults(format: any SampleFileFormat, interval: (start: Double?, end: Double?, depth: Int?, limit: Int?)) {
        let (start, end, depth, limit) = interval
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let (storage, reference) = makeStorages(in: directory, format: format)
        let expected = reference.tree(for: ["root"], from: start.map(time), to: end.map(time), depth: depth, limitPerNode: limit)
        let result = storage.tree(for: ["root"], from: start.map(time), to: end.map(time), depth: depth, limitPerNode: limit)
        #expect(result.isEqual(to: expected, timeTolerance: tolerance), "\(result)\n!=\n\(expected)")
    }

    @Test("Delete intervals", arguments: Self.formats, [
        (nil, nil, 0, nil),
        (nil, 3.0, 0, nil),
        (2.0, nil, 0, nil),
        (1.0, 4.0, 0, nil),
        (4.0, 1.0, 0, nil),
        (nil, nil, 1, nil),
        (nil, 3.0, 1, nil),
        (1.0, 4.0, nil, nil),
        // Limited deletions
        (nil, nil, nil, 1),
        (nil, nil, 0, 2),
        (nil, 3.0, nil, 1),
        (2.0, nil, nil, 1),
        (1.0, 4.0, nil, 2),
        (4.0, 1.0, nil, 1),
        (nil, nil, nil, 0),
    ] as [(Double?, Double?, Int?, Int?)])
    func delete(format: any SampleFileFormat, interval: (start: Double?, end: Double?, depth: Int?, limit: Int?)) {
        let (start, end, depth, limit) = interval
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let (storage, reference) = makeStorages(in: directory, format: format)
        storage.delete(path: ["root"], from: start.map(time), to: end.map(time), depth: depth, limitPerNode: limit)
        reference.delete(path: ["root"], from: start.map(time), to: end.map(time), depth: depth, limitPerNode: limit)
        let expected = reference.tree(for: ["root"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        let result = storage.tree(for: ["root"], from: nil, to: nil, depth: nil, limitPerNode: nil)
        #expect(result.isEqual(to: expected, timeTolerance: tolerance), "\(result)\n!=\n\(expected)")
    }

    @Test("Delete removes empty directories", arguments: Self.formats)
    func deleteRemovesDirectories(format: any SampleFileFormat) throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let (storage, _) = makeStorages(in: directory, format: format)
        storage.delete(path: ["root"], from: nil, to: nil, depth: nil)
        #expect(storage.tree(for: [], from: nil, to: nil, depth: nil, limitPerNode: nil).children.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test("Data persists across instances", arguments: Self.formats)
    func persistence(format: any SampleFileFormat) {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let (_, reference) = makeStorages(in: directory, format: format)
        let reopened = FileStorage(directory: directory, format: format)
        let expected = reference.tree(for: [], from: nil, to: nil, depth: nil, limitPerNode: nil)
        let result = reopened.tree(for: [], from: nil, to: nil, depth: nil, limitPerNode: nil)
        #expect(result.isEqual(to: expected, timeTolerance: tolerance), "\(result)\n!=\n\(expected)")
    }

    @Test("Out-of-order samples are sorted", arguments: Self.formats)
    func outOfOrder(format: any SampleFileFormat) {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let storage = FileStorage(directory: directory, format: format)
        storage.accept(.integer(3), for: ["a"], at: time(3))
        storage.accept(.integer(1), for: ["a"], at: time(1))
        storage.accept(.integer(4), for: ["a"], at: time(4))
        storage.accept(.integer(2), for: ["a"], at: time(2))
        // A sample with an existing timestamp replaces the existing sample
        storage.accept(.integer(5), for: ["a"], at: time(4))
        let expected: [Value] = [.integer(1), .integer(2), .integer(3), .integer(5)]
        #expect(storage.samples(for: ["a"]).map(\.value) == expected)
        #expect(FileStorage(directory: directory, format: format).samples(for: ["a"]).map(\.value) == expected)
    }

    @Test("New samples are appended", arguments: Self.formats)
    func append(format: any SampleFileFormat) throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let fileURL = directory.appendingPathComponent(format.fileName)
        let storage = FileStorage(directory: directory, format: format)
        storage.accept(.integer(1), at: time(1))
        let initial = try Data(contentsOf: fileURL)
        let fileNumber = try fileNumber(of: fileURL)
        storage.accept(.integer(2), at: time(2))
        storage.accept(.integer(3), at: time(2))
        let appended = try Data(contentsOf: fileURL)
        #expect(appended.count > initial.count)
        #expect(appended.prefix(initial.count) == initial)
        // A new instance needs to read the newest timestamp from the file first
        let reopened = FileStorage(directory: directory, format: format)
        reopened.accept(.integer(4), at: time(3))
        #expect(try Data(contentsOf: fileURL).prefix(appended.count) == appended)
        // The sample with the duplicate timestamp replaces the existing one
        #expect(reopened.samples(for: []).map(\.value) == [.integer(1), .integer(3), .integer(4)])
        // Appending modifies the file in place, while rewriting replaces it atomically
        #expect(try self.fileNumber(of: fileURL) == fileNumber)
        reopened.accept(.integer(0), at: time(0))
        #expect(try self.fileNumber(of: fileURL) != fileNumber)
    }

    /// The file system number (inode) of a file
    private func fileNumber(of url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
    }

    @Test("Text format is readable")
    func textFormat() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let storage = FileStorage(directory: directory, format: .text)
        storage.accept(.integer(5), for: ["a"], at: Date(timeIntervalSince1970: 1764240000.25))
        storage.accept(.string("two\nlines"), for: ["a"], at: Date(timeIntervalSince1970: 1764240001))
        let fileURL = directory.appendingPathComponent("a").appendingPathComponent("samples.txt")
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(text == "1764240000.25 [\"integer\",5]\n1764240001.0 [\"string\",\"two\\nlines\"]\n")
        #expect(storage.samples(for: ["a"]).map(\.value) == [.integer(5), .string("two\nlines")])
    }

    @Test("Text format rejects values with line breaks")
    func textFormatRejectsBinaryValues() throws {
        let format = TextSampleFileFormat(valueEncoding: BinaryValueEncoding())
        // The zig-zag encoding of 5 is 0x0A, a line feed
        #expect(throws: TextSampleFileFormat.FormatError.self) {
            try format.encode([Sample(value: .integer(5), timestamp: time(1))])
        }
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let storage = FileStorage(directory: directory, format: format)
        storage.accept(.integer(5), at: time(1))
        #expect(storage.samples(for: []).isEmpty)
    }

    /// A format storing only the values as a JSON list per line, with all timestamps set to a fixed date
    private struct ValuesOnlyFormat: SampleFileFormat {

        let fileName = "values.jsonl"

        func encode(_ samples: [Sample]) throws -> Data {
            Data(try samples.flatMap { try JSONValueEncoding().encode($0.value) + [UInt8(ascii: "\n")] })
        }

        func decode(_ data: Data) throws -> [Sample] {
            try data.split(separator: UInt8(ascii: "\n")).map {
                Sample(value: try JSONValueEncoding().decode(Data($0)), timestamp: Date(timeIntervalSince1970: 0))
            }
        }
    }

    @Test("Custom format")
    func customFormat() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let storage = FileStorage(directory: directory, format: ValuesOnlyFormat())
        storage.accept(.integer(1), for: ["a"], at: time(1))
        storage.accept(.string("x"), for: ["a"], at: time(2))
        let text = try String(contentsOf: directory.appendingPathComponent("a").appendingPathComponent("values.jsonl"), encoding: .utf8)
        #expect(text == "[\"integer\",1]\n[\"string\",\"x\"]\n")
        // The format stores no timestamps, so the second sample replaces the first one (same timestamp)
        #expect(storage.samples(for: ["a"]).map(\.value) == [.string("x")])
        // The file name of the format is reserved
        let plain = FileStorage(directory: directory, format: ValuesOnlyFormat(), naming: .plain)
        plain.accept(.integer(1), for: ["values.jsonl"], at: time(1))
        #expect(plain.childValues(of: []) == ["a": .string("x")])
    }

    @Test("Text files can be edited")
    func editedTextFile() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = "\n1002 [\"integer\",2]\r\n\n1001 [\"integer\",1]\n"
        try text.write(to: directory.appendingPathComponent("samples.txt"), atomically: true, encoding: .utf8)
        let storage = FileStorage(directory: directory, format: .text)
        #expect(storage.samples(for: []).map(\.value) == [.integer(1), .integer(2)])
        storage.accept(.integer(3), at: time(1000))
        #expect(storage.samples(for: []).map(\.value) == [.integer(1), .integer(2), .integer(3)])
    }

    @Test("Special path components")
    func specialComponents() {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let components = ["", ".", "..", "samples.bin", "samples.txt", "a/b", "A", "a", "^a", "%", "%61", "Grüße 🌱", "with space"]
        let storage = FileStorage(directory: directory)
        for (index, component) in components.enumerated() {
            storage.accept(.integer(index), for: ["root", component], at: time(1))
        }
        let reopened = FileStorage(directory: directory)
        let values = reopened.childValues(of: ["root"])
        #expect(values.count == components.count)
        for (index, component) in components.enumerated() {
            #expect(values[component] == .integer(index), "\(component)")
        }
    }

    @Test("Case-sensitive naming")
    func caseSensitiveNaming() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        // Only one case per letter, since the temporary directory may be on a case-insensitive file system
        let components = ["Room", "^a", "%5Eb", "Light.Level"]
        let storage = FileStorage(directory: directory, naming: .caseSensitive)
        for (index, component) in components.enumerated() {
            storage.accept(.integer(index), for: [component], at: time(1))
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(Set(names) == ["Room", "%5Ea", "%255Eb", "Light%2ELevel"])

        let reopened = FileStorage(directory: directory, naming: .caseSensitive)
        let values = reopened.childValues(of: [])
        #expect(values.count == components.count)
        for (index, component) in components.enumerated() {
            #expect(values[component] == .integer(index), "\(component)")
        }
        // With escaping, directory names containing uppercase letters are not recognized
        #expect(FileStorage(directory: directory).childValues(of: []).keys.sorted() == ["^a"])
    }

    @Test("Plain naming")
    func plainNaming() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let storage = FileStorage(directory: directory, naming: .plain)
        let components = ["Room", "light level", "Grüße 🌱", "%61", "^a", "a.b"]
        for (index, component) in components.enumerated() {
            storage.accept(.integer(index), for: ["root", component], at: time(1))
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("root").path)
        #expect(Set(names) == Set(components))
        let values = FileStorage(directory: directory, naming: .plain).childValues(of: ["root"])
        #expect(values.count == components.count)
        for (index, component) in components.enumerated() {
            #expect(values[component] == .integer(index), "\(component)")
        }
    }

    @Test("Unsupported components are rejected", arguments: ["", ".", "..", ".hidden", "a/b", "samples.bin", "samples.txt", String(repeating: "x", count: 256)])
    func unsupportedComponents(component: String) throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let storage = FileStorage(directory: directory, naming: .plain)
        storage.accept(.integer(1), for: ["root", component, "child"], at: time(1))
        storage.accept(.integer(2), for: ["root", "valid"], at: time(1))
        // Other samples are still stored
        #expect(storage.childValues(of: ["root"]) == ["valid": .integer(2)])
        #expect(storage.value(for: ["root", component, "child"]) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("root").path) == ["valid"])
        storage.delete(path: ["root", component], from: nil, to: nil, depth: nil)
        #expect(storage.value(for: ["root", "valid"]) == .integer(2))
    }

    /// A naming that maps multiple directory names to the same component
    private struct LowercasedNaming: DirectoryNaming {

        func directoryName(for component: PathComponent) -> String? {
            component.lowercased()
        }

        func component(forDirectoryName name: String) -> PathComponent? {
            name.lowercased()
        }
    }

    @Test("Custom naming")
    func customNaming() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let storage = FileStorage(directory: directory, naming: LowercasedNaming())
        storage.accept(.integer(1), for: ["Room"], at: time(1))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["room"])
        #expect(storage.value(for: ["room"]) == .integer(1))
        #expect(storage.childValues(of: []) == ["room": .integer(1)])
    }

    @Test("Foreign files are ignored")
    func foreignFiles() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let storage = FileStorage(directory: directory)
        storage.accept(.integer(1), for: ["a"], at: time(1))
        let nodeURL = directory.appendingPathComponent("a")
        try Data().write(to: nodeURL.appendingPathComponent(".DS_Store"))
        try FileManager.default.createDirectory(at: nodeURL.appendingPathComponent("Invalid"), withIntermediateDirectories: true)
        #expect(storage.tree(for: ["a"], from: nil, to: nil, depth: nil, limitPerNode: nil).children.isEmpty)
        // Directories with only foreign files are still removed when empty
        storage.delete(path: ["a"], from: nil, to: nil, depth: nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test("Corrupted files are not overwritten")
    func corruptedFile() throws {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        FileStorage(directory: directory).accept(.integer(1), for: ["a"], at: time(1))
        let fileURL = directory.appendingPathComponent("a").appendingPathComponent("samples.bin")
        let corrupted = Data([1, 2, 3])
        // Write with a new instance, so that the newest timestamp is not known
        let storage = FileStorage(directory: directory)
        try corrupted.write(to: fileURL)
        #expect(storage.samples(for: ["a"]).isEmpty)
        storage.accept(.integer(2), for: ["a"], at: time(2))
        #expect(try Data(contentsOf: fileURL) == corrupted)
    }

    @Test("Usable as SOIL storage")
    func asyncAccess() async {
        let directory = makeDirectory()
        defer { removeDirectory(directory) }
        let storage: any Storage = FileStorage(directory: directory)
        await storage.accept(.integer(1), for: ["a"]).wait()
        #expect(await storage.currentValue(for: ["a"]) == .integer(1))
    }
}
