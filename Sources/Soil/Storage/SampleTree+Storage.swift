/**
 Storage operations on the nodes of a tree, used by the in-memory storages.

 The samples of each node are kept sorted by ascending timestamp,
 with at most one sample per timestamp.
 */
extension SampleTree {

    /**
     Save a tree at this node.

     Inserts all samples of the tree root, and recurses into the children to store the full tree.
     - Parameter tree: The tree to save for this node.
     */
    mutating func save(_ tree: SampleTree) {
        save(tree.samples)

        // Recurse into the tree to store all samples
        for (name, subTree) in tree.children {
            children[name, default: SampleTree()].save(subTree)
        }
    }

    /**
     Save samples at this node.
     - Parameter samples: The samples to save for this node.
     */
    private mutating func save(_ samples: [Sample]) {
        for sample in samples {
            insertSampleIntoHistory(sample.withTimeSet())
        }
    }

    /**
     Insert a single sample into the history at this node.

     The sample is inserted at the correct index to keep the array sorted.
     A node holds at most one sample per timestamp, so an existing sample with the same timestamp is replaced.
     - Parameter sample: The sample to insert
     */
    private mutating func insertSampleIntoHistory(_ sample: Sample) {
        // We assume that most new values will be recent, so check the last value first
        if let last = samples.last, last < sample {
            samples.append(sample)
            return
        }
        // Do a binary search in the sorted array and insert in the right place
        let index = samples.partitioningIndex { $0 >= sample }
        if index < samples.endIndex, samples[index].timestamp == sample.timestamp {
            samples[index] = sample
        } else {
            samples.insert(sample, at: index)
        }
    }

    /**
     Construct a tree in a provided interval with a maximum depth.
     - Parameter start: The start of the requested interval (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the requested interval (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter depth: The number of levels in the sub-tree to include
     - Parameter limitPerNode: The maximum number of values to return (defaults to `nil`, e.g. no limit)
     - Returns: The tree with the samples of each node, sorted and limited as described in ``Provider``.
     */
    func tree(from start: Timestamp? = nil, to end: Timestamp? = nil, depth: Int? = nil, limitPerNode: Int? = nil) -> SampleTree {
        let samples = samples(from: start, to: end, limit: limitPerNode)

        // Only return the value, if depth is reached (negative depths are treated as zero)
        if let depth, depth <= 0 {
            return SampleTree(samples: samples)
        }

        let newDepth = depth?.subtracting(1)
        let children: [PathComponent : SampleTree] = children.mapValues { child in
            child.tree(from: start, to: end, depth: newDepth, limitPerNode: limitPerNode)
        }
        return SampleTree(samples: samples, children: children)
    }

    /**
     Provides the values in a given date range for a path, regardless of the value type.

     The sort order and the `limit` are applied as described in ``Provider``.

     - Parameter start: The start of the requested interval (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the requested interval (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter limit: The maximum number of values to return (defaults to `nil`, e.g. no limit)
     - Returns: The values in the range in sort order, limited to the first `limit` samples.
     */
    private func samples(from start: Timestamp?, to end: Timestamp?, limit: Int?) -> [Sample] {
        guard let start else {
            // No start provided, so use beginning of time
            guard let end else {
                // No start or end, so return the full history in descending order (newest first)
                return selectDescending(samples.indices, limit: limit)
            }
            // No start, but end provided: descending order, end inclusive
            let endIndex = firstIndex(after: end)
            return selectDescending(0..<endIndex, limit: limit)
        }

        guard let end else {
            // Start, but no end, so return in ascending order
            let startIndex = firstIndex(after: start)
            return selectAscending(startIndex..<samples.endIndex, limit: limit)
        }
        guard start < end else {
            // Reverse order requested
            // This case needs to be treated differently, due to start being exclusive and end inclusive
            return selectDescending(from: end, to: start, limit: limit)
        }
        // Both start and end given in "correct" order, so return ascending
        let startIndex = firstIndex(after: start)
        let endIndex = firstIndex(after: end)
        return selectAscending(startIndex..<endIndex, limit: limit)
    }

    /**
     Select all samples between two indices in storage (ascending) order, limited to a maximum count.
     - Parameter range: The range to select from `history`
     - Parameter limit: The optional limit, applied from the lower end of the range
     */
    private func selectAscending(_ range: Range<Int>, limit: Int?) -> [Sample] {
        // Move the end index if the range needs to be limited
        let limitedEndIndex = limit.map { min(range.upperBound, range.lowerBound + $0) } ?? range.upperBound
        return Array(samples[range.lowerBound..<limitedEndIndex])
    }

    /**
     Select samples in the history in a date range in descending order, optionally limited to a maximum count.
     - Parameter start: The lower bound of the interval (inclusive)
     - Parameter end: The upper bound of the interval (exclusive)
     - Parameter limit: The optional count limit to apply, returning only the `limit` newest samples.
     */
    private func selectDescending(from start: Timestamp, to end: Timestamp, limit: Int?) -> [Sample] {
        // The lower index of the subsequence is given by `start`
        // Start is inclusive, so we find the first index larger than or equal to `start`
        let lowerIndex = samples.partitioningIndex { $0.time >= start }
        // The higher index is given by `end`, but exclusive.
        // Since we need the index after the last included element, we select the first index larger than or equal to `end`
        let higherIndex = samples.partitioningIndex { $0.time >= end }
        // Now we select the subrange in descending order, with the limit applied from the higher index
        return selectDescending(lowerIndex..<higherIndex, limit: limit)
    }

    /**
     Select all samples between two indices in reverse (descending) order, limited to a maximum count.

     - Note: The lower bound is inclusive, while the upper bound is exclusive.
     - Parameter range: The range to select from `history`
     - Parameter limit: The optional limit, applied from the upper end of the range
     */
    private func selectDescending(_ range: Range<Int>, limit: Int?) -> [Sample] {
        // Move the higher index if the range needs to be limited
        let limitedLowerIndex = limit.map { max(range.lowerBound, range.upperBound - $0) } ?? range.lowerBound
        // Reverse the subsequence, because the order is expected to be descending
        return Array(samples[limitedLowerIndex..<range.upperBound].reversed())
    }

    /// Return the history index of the first element larger than the given date
    private func firstIndex(after date: Timestamp) -> Int {
        // Find the first index in the array where the sample date is after the given date
        // If all values are smaller than or equal to the given date, then the end index is returned
        return samples.partitioningIndex { $0.time > date }
    }

    /**
     Recursively delete all samples in an interval, with a maximum depth.
     - Parameter start: The start of the interval to delete (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the interval to delete (inclusive, defaults to `nil`, meaning to end of time)
     - Parameter depth: The number of levels to include for deletion below this node
     - Parameter limit: The maximum number of samples to delete for each node, in sort order (`nil` deletes all matching samples)
     */
    mutating func delete(from start: Timestamp?, to end: Timestamp?, depth: Int?, limit: Int?) {
        // Delete samples at this node
        if let limit {
            // Delete the samples that a request with the same parameters would return.
            // Timestamps are unique within a node, so the selected samples are identified by their timestamps.
            let selected = Set(samples(from: start, to: end, limit: limit).map(\.timestamp))
            samples.removeAll { selected.contains($0.timestamp) }
        } else {
            deleteSamples(from: start, to: end)
        }

        // Stop if the maximum depth is reached
        if let depth, depth <= 0 {
            return
        }

        // Recurse to delete child samples
        let newDepth = depth?.subtracting(1)
        for name in children.keys {
            children[name]?.delete(from: start, to: end, depth: newDepth, limit: limit)
        }
        // Remove empty sub-trees, so that deleted instances disappear from the tree
        children = children.filter { !$0.value.hasNoSamplesOrChildren }
    }

    /// Indicate if the node has no samples and no children
    private var hasNoSamplesOrChildren: Bool {
        samples.isEmpty && children.isEmpty
    }

    /**
     Delete all samples at the current node in the given range.

     The deletion works as follows:
     - If neither `start` nor `end` is provided, then all samples are deleted.
     - If only `end` is provided, then all samples with timestamps up to `end` are removed (`end` is inclusive)
     - If only `start` is provided, then all values with timestamps after `start` are deleted (`start` is exclusive)
     - If both `start` and `end` are provided, then all values between `start` and `end` are deleted (`start` is exclusive, `end` is inclusive).
       If `start > end`, then the samples with `end <= t < start` are deleted, and if `start == end`, then no samples are deleted.
     - Parameter start: The start of the interval to delete (exclusive, defaults to `nil`, meaning from beginning of time)
     - Parameter end: The end of the interval to delete (inclusive, defaults to `nil`, meaning to end of time)
     */
    private mutating func deleteSamples(from start: Timestamp?, to end: Timestamp?) {
        guard let start else {
            // No start provided, so use beginning of time
            guard let end else {
                // No end provided, so delete full history
                samples.removeAll()
                return
            }
            // No start, but end provided
            let endIndex = firstIndex(after: end)
            samples.removeSubrange(0..<endIndex)
            return
        }

        guard let end else {
            // Start, but no end, so delete all values after an including `start`
            let startIndex = firstIndex(after: start)
            samples.removeSubrange(startIndex...)
            return
        }
        guard start < end else {
            // Reverse order requested
            // This case needs to be treated differently, due to start being exclusive and end inclusive
            let startIndex = samples.partitioningIndex { $0.time >= end }
            // The end index is given by `start`, but exclusive.
            // Since we need the index after the last included element, we select the first index larger than or equal to `start`
            let endIndex = samples.partitioningIndex { $0.time >= start }
            samples.removeSubrange(startIndex..<endIndex)
            return
        }
        // Both start and end given in "correct" order
        let startIndex = firstIndex(after: start)
        let endIndex = firstIndex(after: end)
        // The start index is exclusive, and the end index is inclusive
        samples.removeSubrange(startIndex..<endIndex)
    }
}
