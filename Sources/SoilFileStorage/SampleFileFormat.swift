import Foundation
import Soil

/**
 The format of the samples files of ``FileStorage``.

 A format converts the samples of a node to the content of a file, and back.
 Encoded samples must be independent of each other (no file header),
 so that new samples can be appended to an existing file:
 Decoding `encode(a) + encode(b)` must produce `a + b`.

 Formats typically use a `ValueEncoding` to encode the values of the samples,
 and only define how the timestamps and values are combined into records.
 This is why `MessageEncoding` is not used: Messages contain entire trees, which can't be appended to.

 The library provides the following formats:
 - ``binary``: A compact binary format, stored in `samples.bin` (default)
 - ``text``: A text format with one sample per line, stored in `samples.txt`, intended for development and debugging
 */
public protocol SampleFileFormat: Sendable {

    /**
     The name of the samples file within each node directory.

     The name is reserved, and is never used as a directory name for a path component.
     */
    var fileName: String { get }

    /**
     Encode samples for a samples file.
     - Parameter samples: The samples to encode, with timestamps set, sorted by ascending timestamp
     - Returns: The encoded samples, which are written to a new file, or appended to an existing file
     - Throws: An error, if the samples could not be encoded
     */
    func encode(_ samples: [Sample]) throws -> Data

    /**
     Decode the samples of a samples file.

     Samples which are not sorted are sorted by ``FileStorage`` after decoding.
     - Parameter data: The content of the samples file
     - Returns: The decoded samples
     - Throws: An error, if the data could not be decoded
     */
    func decode(_ data: Data) throws -> [Sample]
}

extension SampleFileFormat where Self == BinarySampleFileFormat {

    /// A compact binary format, using `BinaryValueEncoding` for values
    public static var binary: Self {
        BinarySampleFileFormat()
    }

    /**
     A binary format, using a custom encoding for values.
     - Parameter valueEncoding: The encoding of the values
     */
    public static func binary(valueEncoding: any ValueEncoding) -> Self {
        BinarySampleFileFormat(valueEncoding: valueEncoding)
    }
}

extension SampleFileFormat where Self == TextSampleFileFormat {

    /// A text format with one sample per line, using `JSONValueEncoding` for values
    public static var text: Self {
        TextSampleFileFormat()
    }

    /**
     A text format with one sample per line, using a custom encoding for values.
     - Parameter valueEncoding: The encoding of the values, which must produce UTF-8 text without line breaks (e.g. `CompactJSONValueEncoding`)
     */
    public static func text(valueEncoding: any ValueEncoding) -> Self {
        TextSampleFileFormat(valueEncoding: valueEncoding)
    }
}

// MARK: - Binary

/**
 A binary samples file format.

 Each sample consists of:
 - The timestamp (`timeIntervalSinceReferenceDate`) as the 8 bytes of the IEEE 754 bit pattern (little endian)
 - The byte count of the encoded value (`UInt32`, little endian)
 - The value, in the tagged form of the value encoding
 */
public struct BinarySampleFileFormat: SampleFileFormat {

    /// An error when encoding or decoding a binary samples file
    public enum FormatError: Error {

        /// The file ends within a sample
        case unexpectedEndOfFile

        /// The encoded value is larger than the maximum size of a sample (4 GB)
        case valueTooLarge(Int)
    }

    /// The encoding of the values
    public let valueEncoding: any ValueEncoding

    public let fileName: String

    /**
     Create a binary samples file format.
     - Parameter valueEncoding: The encoding of the values
     - Parameter fileName: The name of the samples file within each node directory
     */
    public init(valueEncoding: any ValueEncoding = BinaryValueEncoding(), fileName: String = "samples.bin") {
        self.valueEncoding = valueEncoding
        self.fileName = fileName
    }

    public func encode(_ samples: [Sample]) throws -> Data {
        var data = Data()
        for sample in samples {
            let value = try valueEncoding.encode(sample.value)
            guard let count = UInt32(exactly: value.count) else {
                throw FormatError.valueTooLarge(value.count)
            }
            append(sample.time.timeIntervalSinceReferenceDate.bitPattern, to: &data)
            append(count, to: &data)
            data.append(value)
        }
        return data
    }

    public func decode(_ data: Data) throws -> [Sample] {
        // Copy to an array to use zero-based indices
        let bytes = [UInt8](data)
        var index = 0
        var samples: [Sample] = []
        while index < bytes.count {
            let time = Double(bitPattern: try read(UInt64.self, from: bytes, at: &index))
            let count = Int(try read(UInt32.self, from: bytes, at: &index))
            guard index + count <= bytes.count else {
                throw FormatError.unexpectedEndOfFile
            }
            let value = try valueEncoding.decode(Data(bytes[index..<index + count]))
            index += count
            samples.append(Sample(value: value, timestamp: Date(timeIntervalSinceReferenceDate: time)))
        }
        return samples
    }

    private func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private func read<T: FixedWidthInteger>(_ type: T.Type, from bytes: [UInt8], at index: inout Int) throws -> T {
        let size = MemoryLayout<T>.size
        guard index + size <= bytes.count else {
            throw FormatError.unexpectedEndOfFile
        }
        var value: T = 0
        for offset in 0..<size {
            value |= T(bytes[index + offset]) << (offset * 8)
        }
        index += size
        return value
    }
}

// MARK: - Text

/**
 A text samples file format, intended for development and debugging.

 Each line contains one sample: The timestamp (seconds since 1970), a space, and the value
 in the tagged form of the value encoding, e.g. `1764240000.25 ["integer",5]` for `JSONValueEncoding`.
 Empty lines are ignored, and the samples are sorted when reading, so the files can be edited by hand.

 The value encoding must produce UTF-8 text without line breaks, e.g. `JSONValueEncoding` or `CompactJSONValueEncoding`.
 Values which can't be encoded as a single line of text are rejected.

 - Note: Timestamps are converted to seconds since 1970, which may change them by less than a microsecond.
 */
public struct TextSampleFileFormat: SampleFileFormat {

    /// An error when encoding or decoding a text samples file
    public enum FormatError: Error, CustomStringConvertible {

        /// The encoded value is not UTF-8 text, or contains line breaks
        case valueNotSingleLineText

        /// A line has no separator between timestamp and value
        case invalidLine(Int)

        /// The timestamp of a line is not a valid number
        case invalidTimestamp(line: Int)

        public var description: String {
            switch self {
            case .valueNotSingleLineText: "The value encoding did not produce a single line of UTF-8 text"
            case .invalidLine(let line): "Missing separator between timestamp and value in line \(line)"
            case .invalidTimestamp(let line): "Invalid timestamp in line \(line)"
            }
        }
    }

    /// The encoding of the values
    public let valueEncoding: any ValueEncoding

    public let fileName: String

    /**
     Create a text samples file format.
     - Parameter valueEncoding: The encoding of the values, which must produce UTF-8 text without line breaks
     - Parameter fileName: The name of the samples file within each node directory
     */
    public init(valueEncoding: any ValueEncoding = JSONValueEncoding(), fileName: String = "samples.txt") {
        self.valueEncoding = valueEncoding
        self.fileName = fileName
    }

    public func encode(_ samples: [Sample]) throws -> Data {
        var data = Data()
        for sample in samples {
            let value = try valueEncoding.encode(sample.value)
            guard !value.contains(UInt8(ascii: "\n")), !value.contains(UInt8(ascii: "\r")),
                  String(data: value, encoding: .utf8) != nil else {
                throw FormatError.valueNotSingleLineText
            }
            data.append(contentsOf: sample.time.timeIntervalSince1970.description.utf8)
            data.append(UInt8(ascii: " "))
            data.append(value)
            data.append(UInt8(ascii: "\n"))
        }
        return data
    }

    public func decode(_ data: Data) throws -> [Sample] {
        var samples: [Sample] = []
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            let lineNumber = index + 1
            // Ignore empty lines, and allow Windows line endings
            let line = line.last == UInt8(ascii: "\r") ? line.dropLast() : line
            guard !line.allSatisfy({ $0 == UInt8(ascii: " ") }) else {
                continue
            }
            guard let separator = line.firstIndex(of: UInt8(ascii: " ")) else {
                throw FormatError.invalidLine(lineNumber)
            }
            guard let time = Double(String(decoding: line[..<separator], as: UTF8.self)), time.isFinite else {
                throw FormatError.invalidTimestamp(line: lineNumber)
            }
            let value = try valueEncoding.decode(Data(line[line.index(after: separator)...]))
            samples.append(Sample(value: value, timestamp: Timestamp(roundingSecondsSince1970: time)))
        }
        return samples
    }
}
