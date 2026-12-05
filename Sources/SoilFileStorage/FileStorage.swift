import Foundation
import Soil

/**
 A storage that keeps all samples in files within a directory tree.

 The storage follows the same semantics as `InMemoryStorage`, but persists the data to disk.
 Each node of the data tree is represented by a directory, and the samples of a node
 are stored (sorted by timestamp) in one or more files within the directory.
 The content and name of the files are defined by a ``SampleFileFormat`` (e.g. `samples.bin` for ``SampleFileFormat/binary``).

 ```
 <directory>/
   samples.bin                    // Samples of the root path []
   room/
     samples.bin                  // Oldest samples of ["room"]
     samples-1764240000.123.bin   // Samples of ["room"] since 1764240000.123 (seconds since 1970)
     light/
       samples.bin                // Samples of ["room", "light"]
 ```

 ### Segments

 To limit the size of individual files, the samples of a node are split into segments, each covering an interval of time.
 The first segment uses the file name of the format, and contains all samples before the start of the second segment.
 The names of all other segments contain the time at which the segment starts, in seconds since 1970 with millisecond precision.
 Each segment contains all samples from its start (inclusive) until the start of the next segment (exclusive).
 Segments only start at full milliseconds, so samples within the same millisecond are always in the same segment.

 - New samples which are not older than the newest sample of a node are appended to the newest segment.
   A new segment is started if the samples would exceed the maximum file size.
 - Older samples are inserted into the segment covering their timestamp, which rewrites the segment.
   Segments exceeding the maximum file size are split into multiple segments of similar size.
 - Reading samples only reads the segments overlapping the requested interval,
   and stops early if the limit of samples per node is reached (e.g. when requesting the current value).
 - Deleting samples removes all segments completely within the deleted interval, without reading them,
   and only rewrites the segments at the boundaries of the interval.

 The maximum file size is a soft limit: Files may exceed it by the size of one sample,
 or if many samples share the same millisecond.

 ### Directory names

 Path components are converted to directory names by a ``DirectoryNaming``.
 The default (``DirectoryNaming/caseInsensitive``) escapes special characters and uppercase letters,
 so that all components can be stored on all common file systems (e.g. `^room` for `Room`).
 Directories and files with names not produced by the naming (e.g. `.DS_Store`) are ignored.

 ### Synchronization

 The storage provides synchronous access as required by `SynchronousStorage`, since file system operations are blocking anyway.
 Each operation is completed before the function returns, and access is synchronized with an internal lock.
 Errors (e.g. corrupted files, or failed writes) are reported to the logger.

 - Note: The storage assumes exclusive access to the directory.
   Multiple storage instances (or processes) using the same directory may corrupt the data.
 - Note: Splitting a segment writes multiple files, which is not atomic.
   If the process is terminated while splitting, some samples may be duplicated (but never lost).
 */
public final class FileStorage: SynchronousStorage, @unchecked Sendable {

    /// The default maximum size of a samples file (1 MiB)
    public static let defaultMaximumFileSize = 1 << 20

    /// The root directory of the data tree
    public let directory: URL

    /// The format of the samples files
    public let format: any SampleFileFormat

    /// The conversion between path components and directory names
    public let naming: any DirectoryNaming

    /// The maximum size of a samples file (in bytes), or `nil`, if all samples of a node are stored in a single file
    public let maximumFileSize: Int?

    /// The names of the segment files of the format
    private let segmentNames: SegmentFileNames

    /**
     The names of the segment files, which can't be used as directory names.

     Includes the names of the default formats, so that directories never collide with files written in another format.
     */
    private let reservedSegmentNames: [SegmentFileNames]

    /**
     The state of the newest segment of each node that was written, protected by `lock`.

     Used to append new samples to the segment without reading it.
     */
    private var appendStates: [URL: AppendState] = [:]

    /// The logger to report file system errors
    private let logger: any Logger

    /// The file manager used for all file system operations, protected by `lock`
    private let fileManager = FileManager()

    /// The lock to synchronize access from multiple threads
    private let lock = NSLock()

    /**
     Create a file storage.

     The directory is created when the first samples are stored.
     - Parameter directory: The root directory of the data tree
     - Parameter format: The format of the samples files. The same format must be used every time the directory is opened.
     - Parameter naming: The conversion between path components and directory names.
       The same naming must be used every time the directory is opened.
     - Parameter maximumFileSize: The maximum size of a samples file (in bytes), before samples are split into multiple files.
       Set to `nil` to store all samples of a node in a single file.
       The size can be changed when opening the directory again, and applies to new and rewritten files.
     - Parameter logger: The logger to report file system errors (`nil` to ignore errors)
     */
    public init(
        directory: URL,
        format: some SampleFileFormat = .binary,
        naming: some DirectoryNaming = .caseInsensitive,
        maximumFileSize: Int? = FileStorage.defaultMaximumFileSize,
        logger: (any Logger)? = nil
    ) {
        self.directory = directory
        self.format = format
        self.naming = naming
        self.maximumFileSize = maximumFileSize.map { Swift.max(1, $0) }
        self.segmentNames = SegmentFileNames(fileName: format.fileName)
        self.reservedSegmentNames = [format.fileName, BinarySampleFileFormat().fileName, TextSampleFileFormat().fileName]
            .map(SegmentFileNames.init)
        self.logger = logger ?? NoLogger()
    }

    // MARK: Provider

    public func tree(for path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any SampleTree {
        lock.withLock {
            do {
                return tree(at: try url(for: path), from: start, to: end, depth: depth, limit: limitPerNode)
            } catch {
                logger.error("Failed to read tree at \(path): \(error)")
                return ImmutableSampleTree()
            }
        }
    }

    // MARK: Receiver

    @discardableResult
    public func accept(_ tree: any SampleTree, for path: Path) -> any Request {
        lock.withLock {
            do {
                save(tree, at: try url(for: path))
            } catch {
                logger.error("Failed to save tree at \(path): \(error)")
            }
        }
        return CompletedRequest()
    }

    // MARK: Storage

    @discardableResult
    public func delete(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any Request {
        lock.withLock {
            do {
                let nodeURL = try url(for: path)
                // Negative limits are treated as zero
                delete(at: nodeURL, from: start, to: end, depth: depth, limit: limitPerNode.map { max(0, $0) })
                removeEmptyDirectories(from: nodeURL)
            } catch {
                logger.error("Failed to delete samples at \(path): \(error)")
            }
        }
        return CompletedRequest()
    }

    // MARK: Reading

    /**
     Read the tree of a node directory.
     - Returns: The samples of the node, and of the children up to the given depth
     */
    private func tree(at nodeURL: URL, from start: Timestamp?, to end: Timestamp?, depth: Int?, limit: Int?) -> any SampleTree {
        let samples = samples(at: nodeURL, from: start, to: end, limit: limit)
        if let depth, depth <= 0 {
            return ImmutableSampleTree(samples: samples)
        }
        let childDepth = depth.map { $0 - 1 }
        var children: [PathComponent: any SampleTree] = [:]
        for (name, childURL) in childDirectories(of: nodeURL) {
            children[name] = tree(at: childURL, from: start, to: end, depth: childDepth, limit: limit)
        }
        return ImmutableSampleTree(samples: samples, children: children)
    }

    /**
     Select the samples of a node according to the `Provider` sort and limit rules.

     Only the segments overlapping the interval are read, in the requested order,
     until the limit is reached. Segments which can't be read are skipped, and the error is logged.
     */
    private func samples(at nodeURL: URL, from start: Timestamp?, to end: Timestamp?, limit: Int?) -> [Sample] {
        let segments = segments(at: nodeURL)
        let range = SampleRange(start: start, end: end)
        // Same rule as in `selecting(from:to:limit:)`
        let isDescending = start.map { start in end.map { start >= $0 } ?? false } ?? true
        var indices = segments.indices.filter { range.overlaps(segments.bounds(of: $0)) }
        if isDescending {
            indices.reverse()
        }
        // The segments are disjoint and sorted, so the selections of the segments can be concatenated
        var result: [Sample] = []
        for index in indices {
            if let limit, result.count >= limit {
                break
            }
            do {
                let remainingLimit = limit.map { $0 - result.count }
                result += try readSegment(segments[index]).selecting(from: start, to: end, limit: remainingLimit)
            } catch {
                logger.error("Failed to read samples at \(segments[index].url.path): \(error)")
            }
        }
        return result
    }

    /**
     Read the samples of a segment.
     - Returns: The samples of the segment, sorted by ascending timestamp
     - Throws: An error, if the file could not be read or decoded
     */
    private func readSegment(_ segment: Segment) throws -> [Sample] {
        let data = try Data(contentsOf: segment.url)
        var samples = try format.decode(data)
        if !samples.isSortedByTime {
            // Files may be edited by hand, so sort them, keeping the order of samples with equal timestamps
            samples = samples.enumerated()
                .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
                .map(\.element)
        }
        // Samples with an existing timestamp are appended to the files, so keep only the last one for each timestamp
        return samples.removingEarlierDuplicates()
    }

    /**
     Get the segments of a node.
     - Returns: The segments, sorted by their start
     */
    private func segments(at nodeURL: URL) -> [Segment] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: nodeURL.path) else {
            return []
        }
        return names
            .compactMap { name in
                segmentNames.key(forFileName: name).map { Segment(key: $0, url: nodeURL.appendingPathComponent(name, isDirectory: false)) }
            }
            // The first segment has no lower bound, so it is sorted first (keys are clamped, so they are never `Int64.min`)
            .sorted { ($0.key ?? .min) < ($1.key ?? .min) }
    }

    /**
     Get the existing child directories of a node, which represent valid path components.
     - Returns: The child directories, indexed by their path component
     */
    private func childDirectories(of nodeURL: URL) -> [PathComponent: URL] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: nodeURL.path) else {
            return [:]
        }
        var result: [PathComponent: URL] = [:]
        for name in names {
            // Skip the samples files, temporary files, and other files not created by the storage.
            // Also skip non-canonical names, which would map two directories to the same component.
            guard let component = naming.component(forDirectoryName: name),
                  (try? directoryName(for: component)) == name else {
                continue
            }
            let childURL = nodeURL.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: childURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            result[component] = childURL
        }
        return result
    }

    // MARK: Writing

    /**
     Save a tree at a node, and recurse into the children of the tree.
     */
    private func save(_ tree: any SampleTree, at nodeURL: URL) {
        save(tree.samples, at: nodeURL)
        for (name, child) in tree.children {
            do {
                save(child, at: try childURL(of: nodeURL, named: name))
            } catch {
                logger.error("Failed to save tree at \(nodeURL.path): \(error)")
            }
        }
    }

    /**
     Insert samples into the segments of a node.
     */
    private func save(_ newSamples: [Sample], at nodeURL: URL) {
        guard !newSamples.isEmpty else {
            return
        }
        do {
            let encoded = try encode(newSamples)
            // Reading the newest segment also fails for files which can't be decoded, which are then not modified to prevent data loss
            let state = try appendState(at: nodeURL)
            // Append the samples if they are sorted, and not older than the existing samples
            let samples = encoded.map(\.sample)
            let canAppend = state.newest.map { samples[0].time >= $0 } ?? !state.fileExists
            if canAppend, samples.isSortedByTime {
                try append(encoded, to: state, at: nodeURL)
            } else {
                appendStates[nodeURL] = nil
                try insert(samples, at: nodeURL)
            }
        } catch {
            // The files may be partially written, so read them again on the next access
            appendStates[nodeURL] = nil
            logger.error("Failed to save samples at \(nodeURL.path): \(error)")
        }
    }

    /**
     Encode new samples individually.

     The samples are decoded again, so that they are identical to the samples read from the files later
     (e.g. the text format converts timestamps to seconds since 1970).
     This ensures that segment boundaries are consistent with the stored timestamps.
     - Returns: The samples as they will be read from the files, together with their encoded data
     */
    private func encode(_ samples: [Sample]) throws -> [(sample: Sample, data: Data)] {
        try samples.map { sample in
            let data = try format.encode([sample.withTimeSet()])
            let decoded = try format.decode(data)
            guard decoded.count == 1 else {
                throw SampleCountMismatchError(count: decoded.count)
            }
            return (decoded[0], data)
        }
    }

    /**
     Get the state of the newest segment of a node.

     If the state is not known yet, then the newest segment is read to determine its newest sample.
     */
    private func appendState(at nodeURL: URL) throws -> AppendState {
        if let state = appendStates[nodeURL] {
            return state
        }
        guard let segment = segments(at: nodeURL).last else {
            // No samples yet, so start with the first segment
            return AppendState(segment: Segment(key: nil, url: segmentURL(for: nil, in: nodeURL)), fileExists: false, fileSize: 0, newest: nil)
        }
        let samples = try readSegment(segment)
        let fileSize = try fileManager.attributesOfItem(atPath: segment.url.path)[.size] as? Int ?? 0
        let state = AppendState(segment: segment, fileExists: true, fileSize: fileSize, newest: samples.last?.time)
        appendStates[nodeURL] = state
        return state
    }

    /**
     Append samples to the newest segment of a node, and start new segments when the maximum file size is reached.

     The samples must be sorted, and not be older than the newest existing sample.
     */
    private func append(_ samples: [(sample: Sample, data: Data)], to state: AppendState, at nodeURL: URL) throws {
        var state = state
        var pending = Data()
        for (sample, data) in samples {
            let key = segmentKey(for: sample.time)
            let currentSize = state.fileSize + pending.count
            // Only start a new segment at a new millisecond, so that segments don't overlap
            if let maximumFileSize, let newest = state.newest,
               currentSize > 0, currentSize + data.count > maximumFileSize,
               key > segmentKey(for: newest) {
                try write(pending, appendingTo: &state, at: nodeURL)
                pending = Data()
                state = AppendState(segment: Segment(key: key, url: segmentURL(for: key, in: nodeURL)), fileExists: false, fileSize: 0, newest: nil)
            }
            pending.append(data)
            state.newest = sample.time
        }
        try write(pending, appendingTo: &state, at: nodeURL)
        appendStates[nodeURL] = state
    }

    /**
     Append data to the segment of an append state, or create the segment file.
     */
    private func write(_ data: Data, appendingTo state: inout AppendState, at nodeURL: URL) throws {
        guard !data.isEmpty else {
            return
        }
        if state.fileExists {
            let handle = try FileHandle(forWritingTo: state.segment.url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try fileManager.createDirectory(at: nodeURL, withIntermediateDirectories: true)
            try data.write(to: state.segment.url, options: .atomic)
            state.fileExists = true
        }
        state.fileSize += data.count
    }

    /**
     Insert samples into the segments covering their timestamps, and rewrite the affected segments.
     */
    private func insert(_ samples: [Sample], at nodeURL: URL) throws {
        let segments = segments(at: nodeURL)
        // Group the samples by the segment covering their timestamp.
        // Samples before the first segment are inserted into a new first segment (index -1).
        var groups: [Int: [Sample]] = [:]
        for sample in samples {
            let key = segmentKey(for: sample.time)
            let index = segments.partitioningIndex { segment in segment.key.map { $0 > key } ?? false } - 1
            groups[index, default: []].append(sample)
        }
        for (index, newSamples) in groups.sorted(by: { $0.key < $1.key }) {
            let segment = index >= 0 ? segments[index] : Segment(key: nil, url: segmentURL(for: nil, in: nodeURL))
            var samples = index >= 0 ? try readSegment(segment) : []
            for sample in newSamples {
                samples.insertSorted(sample)
            }
            try write(samples, to: segment, at: nodeURL)
        }
    }

    /**
     Write the samples of a segment, or remove the segment, if no samples are left.

     If the samples exceed the maximum file size, then the segment is split into multiple segments of similar size.
     */
    private func write(_ samples: [Sample], to segment: Segment, at nodeURL: URL) throws {
        guard !samples.isEmpty else {
            if fileManager.fileExists(atPath: segment.url.path) {
                try fileManager.removeItem(at: segment.url)
            }
            return
        }
        let encoded = try samples.map { try format.encode([$0]) }
        let totalSize = encoded.reduce(0) { $0 + $1.count }
        var chunks: [(key: Int64?, data: Data)] = [(segment.key, Data())]
        // Use chunks of similar size, so that inserting more samples doesn't immediately split a segment again
        let chunkCount = maximumFileSize.map { (totalSize + $0 - 1) / $0 } ?? 1
        let chunkSize = totalSize / Swift.max(1, chunkCount)
        for (index, data) in encoded.enumerated() {
            // Only start a new segment at a new millisecond, so that segments don't overlap
            if chunkCount > 1, index > 0, chunks[chunks.count - 1].data.count >= chunkSize {
                let key = segmentKey(for: samples[index].time)
                if key > segmentKey(for: samples[index - 1].time) {
                    chunks.append((key, Data()))
                }
            }
            chunks[chunks.count - 1].data.append(data)
        }
        try fileManager.createDirectory(at: nodeURL, withIntermediateDirectories: true)
        // Write the new segments first, so that samples are duplicated instead of lost if the operation fails
        for chunk in chunks.dropFirst() {
            try chunk.data.write(to: segmentURL(for: chunk.key, in: nodeURL), options: .atomic)
        }
        try chunks[0].data.write(to: segment.url, options: .atomic)
    }

    // MARK: Deleting

    /**
     Recursively delete the samples in an interval, with a maximum depth.

     Child directories which become empty are removed.
     - Parameter limit: The maximum number of samples to delete for each node, in sort order (`nil` deletes all matching samples)
     */
    private func delete(at nodeURL: URL, from start: Timestamp?, to end: Timestamp?, depth: Int?, limit: Int?) {
        if let limit {
            deleteSamples(at: nodeURL, from: start, to: end, limit: limit)
        } else {
            deleteSamples(at: nodeURL, from: start, to: end)
        }
        if let depth, depth <= 0 {
            return
        }
        let childDepth = depth.map { $0 - 1 }
        for childURL in childDirectories(of: nodeURL).values {
            delete(at: childURL, from: start, to: end, depth: childDepth, limit: limit)
            removeIfEmpty(childURL)
        }
    }

    /**
     Delete the samples of a node in an interval.

     Segments completely within the interval are removed without reading them.
     */
    private func deleteSamples(at nodeURL: URL, from start: Timestamp?, to end: Timestamp?) {
        appendStates[nodeURL] = nil
        let range = SampleRange(start: start, end: end)
        let segments = segments(at: nodeURL)
        for (index, segment) in segments.enumerated() {
            let bounds = segments.bounds(of: index)
            do {
                if range.covers(bounds) {
                    try fileManager.removeItem(at: segment.url)
                } else if range.overlaps(bounds) {
                    let samples = try readSegment(segment)
                    let remaining = samples.removing(from: start, to: end)
                    if remaining.count != samples.count {
                        try write(remaining, to: segment, at: nodeURL)
                    }
                }
            } catch {
                logger.error("Failed to delete samples at \(segment.url.path): \(error)")
            }
        }
    }

    /**
     Delete the first samples of a node in an interval, in the sort order of requests.

     The samples are selected as for a request with the same parameters, and removed from the segments containing them.
     - Parameter limit: The maximum number of samples to delete
     */
    private func deleteSamples(at nodeURL: URL, from start: Timestamp?, to end: Timestamp?, limit: Int) {
        // Timestamps are unique within a node, so the selected samples are identified by their timestamps
        let selected = Set(samples(at: nodeURL, from: start, to: end, limit: limit).map(\.timestamp))
        guard !selected.isEmpty else {
            return
        }
        appendStates[nodeURL] = nil
        let range = SampleRange(start: start, end: end)
        let segments = segments(at: nodeURL)
        for (index, segment) in segments.enumerated() where range.overlaps(segments.bounds(of: index)) {
            do {
                let samples = try readSegment(segment)
                let remaining = samples.filter { !selected.contains($0.timestamp) }
                if remaining.count != samples.count {
                    try write(remaining, to: segment, at: nodeURL)
                }
            } catch {
                logger.error("Failed to delete samples at \(segment.url.path): \(error)")
            }
        }
    }

    /**
     Remove the directory of a node and its ancestors, as long as they are empty.

     The root directory of the storage is never removed.
     */
    private func removeEmptyDirectories(from nodeURL: URL) {
        let rootPath = directory.standardizedFileURL.path
        var current = nodeURL
        while current.standardizedFileURL.path != rootPath, removeIfEmpty(current) {
            current = current.deletingLastPathComponent()
        }
    }

    /**
     Remove the directory of a node, if it contains no samples and no child nodes.
     - Returns: `true`, if the directory was removed
     */
    @discardableResult
    private func removeIfEmpty(_ nodeURL: URL) -> Bool {
        guard fileManager.fileExists(atPath: nodeURL.path),
              segments(at: nodeURL).isEmpty,
              childDirectories(of: nodeURL).isEmpty else {
            return false
        }
        do {
            // Also removes files not created by the storage, e.g. `.DS_Store`
            try fileManager.removeItem(at: nodeURL)
            return true
        } catch {
            logger.error("Failed to remove empty directory \(nodeURL.path): \(error)")
            return false
        }
    }

    // MARK: Paths

    /// The directory of a node
    private func url(for path: Path) throws -> URL {
        try path.reduce(directory) { try childURL(of: $0, named: $1) }
    }

    /// The directory of a child node
    private func childURL(of nodeURL: URL, named name: PathComponent) throws -> URL {
        nodeURL.appendingPathComponent(try directoryName(for: name), isDirectory: true)
    }

    /**
     Convert a path component to a directory name, and ensure that the name can be used for a node.
     - Throws: ``UnsupportedPathComponentError``, if the naming doesn't provide a valid directory name
     */
    private func directoryName(for component: PathComponent) throws -> String {
        guard let name = naming.directoryName(for: component),
              !name.isEmpty,
              !name.hasPrefix("."),
              !name.contains("/"),
              !name.contains("\0"),
              !reservedSegmentNames.contains(where: { $0.key(forFileName: name) != nil }),
              name.utf8.count <= 255 else {
            throw UnsupportedPathComponentError(component: component)
        }
        return name
    }

    /// The file of a segment of a node
    private func segmentURL(for key: Int64?, in nodeURL: URL) -> URL {
        nodeURL.appendingPathComponent(segmentNames.fileName(for: key), isDirectory: false)
    }
}

// MARK: - Segments

/**
 A file containing the samples of a node within an interval of time.
 */
private struct Segment {

    /// The start of the segment (milliseconds since 1970, see `segmentKey(for:)`), or `nil` for the first segment, which has no lower bound
    let key: Int64?

    /// The file of the segment
    let url: URL
}

/**
 The state of the newest segment of a node, used to append samples.
 */
private struct AppendState {

    /// The newest segment
    var segment: Segment

    /// Indicate if the file of the segment exists
    var fileExists: Bool

    /// The size of the segment file
    var fileSize: Int

    /// The timestamp of the newest sample in the segment, or `nil`, if the segment has no samples
    var newest: Timestamp?
}

/**
 The interval covered by a segment, as segment keys.
 */
private struct SegmentBounds {

    /// The lower bound (inclusive), or `nil` for no lower bound
    let lower: Int64?

    /// The upper bound (exclusive), or `nil` for no upper bound
    let upper: Int64?
}

private extension Array where Element == Segment {

    /// The interval covered by a segment, which ends at the start of the next segment
    func bounds(of index: Int) -> SegmentBounds {
        SegmentBounds(lower: self[index].key, upper: index + 1 < count ? self[index + 1].key : nil)
    }
}

/**
 Get the segment key of a timestamp, which is the number of full milliseconds since 1970.

 A segment contains all samples with keys between the key of the segment (inclusive) and the key of the next segment (exclusive).
 The function is monotonic, so the samples of the segments are in the same order as the segments.
 */
private func segmentKey(for time: Timestamp) -> Int64 {
    let milliseconds = (time.timeIntervalSince1970 * 1000).rounded(.down)
    guard !milliseconds.isNaN else {
        return 0
    }
    // Clamp to a range that can be represented in file names
    return Int64(Swift.min(Swift.max(milliseconds, -9.2e18), 9.2e18))
}

/**
 The interval of a read or delete operation, used to select the affected segments.

 The bounds are compared using segment keys, which is conservative:
 A segment is only skipped (or fully deleted) if it certainly contains no samples outside (or inside) the interval.
 */
private struct SampleRange {

    /// The lower bound of the interval, or `nil` for no lower bound
    let lower: Timestamp?

    /// The upper bound of the interval, or `nil` for no upper bound
    let upper: Timestamp?

    /**
     Create the range for the parameters of `tree(for:from:to:depth:limitPerNode:)` or `delete(path:from:to:depth:limitPerNode:)`.
     */
    init(start: Timestamp?, end: Timestamp?) {
        if let start, let end {
            // Reversed intervals cover the same samples (except for the inclusive bound)
            self.lower = Swift.min(start, end)
            self.upper = Swift.max(start, end)
        } else {
            self.lower = start
            self.upper = end
        }
    }

    /// Check if the interval may contain samples of a segment
    func overlaps(_ bounds: SegmentBounds) -> Bool {
        if let upper, let segmentLower = bounds.lower, segmentKey(for: upper) < segmentLower {
            return false
        }
        if let lower, let segmentUpper = bounds.upper, segmentKey(for: lower) >= segmentUpper {
            return false
        }
        return true
    }

    /// Check if the interval contains all possible samples of a segment
    func covers(_ bounds: SegmentBounds) -> Bool {
        if let lower {
            // The interval excludes samples at `lower`, so all samples must have a larger key
            guard let segmentLower = bounds.lower, segmentKey(for: lower) < segmentLower else {
                return false
            }
        }
        if let upper {
            guard let segmentUpper = bounds.upper, segmentKey(for: upper) >= segmentUpper else {
                return false
            }
        }
        return true
    }
}

/**
 The file names of the segments of a node.

 The first segment uses the file name of the format (e.g. `samples.bin`).
 The other segments insert their start in seconds since 1970 before the extension (e.g. `samples-1764240000.123.bin`).
 */
private struct SegmentFileNames {

    /// The name of the first segment
    let firstSegmentName: String

    /// The start of the names of the other segments
    private let prefix: String

    /// The end of the names of the other segments (the file extension)
    private let suffix: String

    init(fileName: String) {
        self.firstSegmentName = fileName
        if let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex {
            self.prefix = fileName[..<dot] + "-"
            self.suffix = String(fileName[dot...])
        } else {
            self.prefix = fileName + "-"
            self.suffix = ""
        }
    }

    /// The file name of a segment
    func fileName(for key: Int64?) -> String {
        guard let key else {
            return firstSegmentName
        }
        let magnitude = key.magnitude
        let milliseconds = String(magnitude % 1000)
        let fraction = String(repeating: "0", count: 3 - milliseconds.count) + milliseconds
        return prefix + (key < 0 ? "-" : "") + "\(magnitude / 1000)." + fraction + suffix
    }

    /**
     Get the key of a segment from its file name.
     - Returns: `.some(nil)` for the first segment, `.some(key)` for other segments, and `nil` for other files
     */
    func key(forFileName name: String) -> Int64?? {
        if name == firstSegmentName {
            return .some(nil)
        }
        guard name.count > prefix.count + suffix.count, name.hasPrefix(prefix), name.hasSuffix(suffix) else {
            return nil
        }
        var string = name.dropFirst(prefix.count).dropLast(suffix.count)
        let isNegative = string.hasPrefix("-")
        if isNegative {
            string = string.dropFirst()
        }
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let seconds = Int64(parts[0]), let milliseconds = Int64(parts[1]) else {
            return nil
        }
        let (product, overflow) = seconds.multipliedReportingOverflow(by: 1000)
        let (magnitude, overflow2) = product.addingReportingOverflow(milliseconds)
        guard !overflow, !overflow2 else {
            return nil
        }
        let key = isNegative ? -magnitude : magnitude
        // Reject non-canonical names (e.g. `+1.000`, `1.5`, or `-0.000`)
        guard fileName(for: key) == name else {
            return nil
        }
        return .some(key)
    }
}

// MARK: - Errors

/**
 The error when a path component can't be converted to a valid directory name.
 */
private struct UnsupportedPathComponentError: Error, CustomStringConvertible {

    let component: PathComponent

    var description: String {
        "No valid directory name for path component '\(component)'"
    }
}

/**
 The error when a format doesn't decode an encoded sample to a single sample.
 */
private struct SampleCountMismatchError: Error, CustomStringConvertible {

    let count: Int

    var description: String {
        "The format decoded an encoded sample to \(count) samples"
    }
}

// MARK: - Sample selection

private extension Array where Element == Sample {

    /**
     Insert a sample, keeping the array sorted by ascending timestamp.

     A node holds at most one sample per timestamp, so an existing sample with the same timestamp is replaced.
     */
    mutating func insertSorted(_ sample: Sample) {
        // Most new samples are recent, so check the end first
        if let last, last.time < sample.time {
            append(sample)
            return
        }
        let index = partitioningIndex { $0.time >= sample.time }
        if index < endIndex, self[index].time == sample.time {
            self[index] = sample
        } else {
            insert(sample, at: index)
        }
    }

    /**
     Remove samples with the same timestamp as a following sample.

     The array must be sorted by ascending timestamp, with samples of equal timestamps in the order they were stored.
     */
    func removingEarlierDuplicates() -> [Sample] {
        var result: [Sample] = []
        result.reserveCapacity(count)
        for sample in self {
            if let last = result.last, last.timestamp == sample.timestamp {
                result[result.count - 1] = sample
            } else {
                result.append(sample)
            }
        }
        return result
    }

    /// Indicate if the samples are sorted by ascending timestamp
    var isSortedByTime: Bool {
        zip(self, dropFirst()).allSatisfy { $0.time <= $1.time }
    }

    /**
     Select samples according to the `Provider` sort and limit rules.
     */
    func selecting(from start: Timestamp?, to end: Timestamp?, limit: Int?) -> [Sample] {
        guard let start else {
            guard let end else {
                // Full history, descending
                return descending(indices, limit: limit)
            }
            // Up to `end` (inclusive), descending
            return descending(0..<partitioningIndex { $0.time > end }, limit: limit)
        }
        guard let end else {
            // After `start` (exclusive), ascending
            return ascending(partitioningIndex { $0.time > start }..<endIndex, limit: limit)
        }
        guard start < end else {
            // Reversed interval: `end` (inclusive) to `start` (exclusive), descending
            let lower = partitioningIndex { $0.time >= end }
            let upper = partitioningIndex { $0.time >= start }
            return descending(lower..<Swift.max(lower, upper), limit: limit)
        }
        let lower = partitioningIndex { $0.time > start }
        let upper = partitioningIndex { $0.time > end }
        return ascending(lower..<Swift.max(lower, upper), limit: limit)
    }

    private func ascending(_ range: Range<Int>, limit: Int?) -> [Sample] {
        let upper = limit.map { Swift.min(range.upperBound, range.lowerBound + $0) } ?? range.upperBound
        return Array(self[range.lowerBound..<upper])
    }

    private func descending(_ range: Range<Int>, limit: Int?) -> [Sample] {
        let lower = limit.map { Swift.max(range.lowerBound, range.upperBound - $0) } ?? range.lowerBound
        return self[lower..<range.upperBound].reversed()
    }

    /**
     Remove the samples in an interval, following the same rules as `InMemoryStorage`.
     */
    func removing(from start: Timestamp?, to end: Timestamp?) -> [Sample] {
        filter { sample in
            let time = sample.time
            if let start, let end, start > end {
                // Reversed interval: `end` (inclusive) to `start` (exclusive)
                return !(time >= end && time < start)
            }
            // `start` is exclusive and `end` inclusive
            return !((start.map { time > $0 } ?? true) && (end.map { time <= $0 } ?? true))
        }
    }
}
