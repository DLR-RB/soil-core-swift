
/**
 A set of inclusion and exclusion rules for paths, as used by subscriptions.

 A rule at a path with a depth `d` applies to the path and all paths up to `d` levels below it,
 where a depth of `nil` covers the full sub-tree, and negative depths are treated as zero.

 To decide if a path is included, the nodes along the path are traversed from the deepest one towards the root,
 and the first node with an applicable rule decides.
 Within a node, the rule with the smaller depth takes precedence.
 If no rule applies, the path is not included.

 It's possible for multiple inclusions and exclusions to be specified for the same path,
 e.g. `include(depth: 3)`, `exclude(depth: 2)`, `include(depth: 1)`.
 Adding a rule removes the opposite rule with the same depth at the path.

 The rules are a value type, so they can be shared between concurrent contexts, e.g. to define access policies.
 */
public struct PathRules: Sendable, Tree {

    /// The nodes below this node, indexed by their name
    var children: [PathComponent : PathRules] = [:]

    /// The inclusion rules of the node, sorted by smallest depth first (`nil` last)
    private var inclusions: [Int?] = []

    /// The exclusion rules of the node, sorted by smallest depth first (`nil` last)
    private var exclusions: [Int?] = []

    /**
     Create an empty set of rules, which includes no paths.
     */
    public init() { }

    // MARK: Statistics

    /// Indicate if any rules are present at this node
    var hasRules: Bool {
        !inclusions.isEmpty || !exclusions.isEmpty
    }

    /// The number of rules at this node
    var numberOfRules: Int {
        inclusions.count + exclusions.count
    }

    /// The total number of rules for all nodes
    public var totalNumberOfRules: Int {
        children.values.reduce(numberOfRules) { $0 + $1.totalNumberOfRules }
    }

    /// Indicate if any rules are defined
    public var hasRulesInTree: Bool {
        hasRules || children.values.contains { $0.hasRulesInTree }
    }

    /**
     Indicate if the node does not contain any rules or children
     - Note: This property does not check if child nodes are empty
     */
    public var isEmpty: Bool {
        !hasRules && children.isEmpty
    }

    /// The total number of nodes, including this node
    var numberOfNodes: Int {
        children.values.reduce(1) { $0 + $1.numberOfNodes }
    }

    // MARK: Modification

    /**
     Include a path.

     Adding an inclusion removes an existing exclusion of the same depth at the path.
     - Parameter path: The path to include
     - Parameter depth: The number of levels below the path to include (`nil` for the full sub-tree)
     */
    public mutating func include(_ path: Path, depth: Int?) {
        let depth = depth.map { max(0, $0) }
        modifyNode(at: path[...]) { node in
            node.exclusions.removeAll { $0 == depth }
            node.inclusions.insertSorted(depth)
        }
    }

    /**
     Exclude a path.

     Adding an exclusion removes an existing inclusion of the same depth at the path.
     - Parameter path: The path to exclude
     - Parameter depth: The number of levels below the path to exclude (`nil` for the full sub-tree)
     */
    public mutating func exclude(_ path: Path, depth: Int?) {
        let depth = depth.map { max(0, $0) }
        modifyNode(at: path[...]) { node in
            node.inclusions.removeAll { $0 == depth }
            node.exclusions.insertSorted(depth)
        }
    }

    /**
     Delete the rules at a path and up to a depth below it.

     Nodes without rules are removed afterwards.
     - Parameter path: The path for which to delete rules
     - Parameter depth: The number of levels below the path to delete rules for (`nil` for the full sub-tree)
     */
    public mutating func deleteRules(at path: Path, depth: Int?) {
        deleteRules(at: path[...], depth: depth)
    }

    /**
     Delete all rules.
     */
    public mutating func deleteAllRules() {
        self = .init()
    }

    private mutating func modifyNode(at path: ArraySlice<PathComponent>, _ modify: (inout PathRules) -> Void) {
        guard let component = path.first else {
            modify(&self)
            return
        }
        children[component, default: .init()].modifyNode(at: path.dropFirst(), modify)
    }

    private mutating func deleteRules(at path: ArraySlice<PathComponent>, depth: Int?) {
        guard let component = path.first else {
            deleteRules(depth: depth)
            return
        }
        guard var child = children[component] else {
            // No rules exist for the path
            return
        }
        child.deleteRules(at: path.dropFirst(), depth: depth)
        children[component] = child.isEmpty ? nil : child
    }

    private mutating func deleteRules(depth: Int?) {
        inclusions = []
        exclusions = []
        // Stop at the depth (negative depths are treated as zero)
        if let depth, depth <= 0 {
            return
        }
        let childDepth = depth.map { $0 - 1 }
        children = children.compactMapValues { child in
            var child = child
            child.deleteRules(depth: childDepth)
            return child.isEmpty ? nil : child
        }
    }

    // MARK: Queries

    /**
     Check if a path is included by the rules.
     - Parameter path: The path to check
     - Returns: `true`, if a rule includes the path
     */
    public func isIncluded(_ path: Path) -> Bool {
        chain(for: path).isIncluded(depth: 0)
    }

    /**
     Check if all paths in a region are included.

     The check is conservative: It may return `false` for some fully included regions,
     which only means that the region has to be checked node by node, e.g. using ``reduce(_:at:keepingEmptyNodes:)``.
     - Parameter path: The root of the region
     - Parameter depth: The number of levels below the path (`nil` for the full sub-tree)
     */
    public func includesAll(at path: Path, depth: Int?) -> Bool {
        let chain = chain(for: path)
        // Any exclusion inside the region may restrict the region
        guard !chain.last.containsRule(excluding: true, withinDepth: depth) else {
            return false
        }
        // Inclusions inside the region can only add paths,
        // so the region is covered if the rules above include every level
        guard let depth else {
            return chain.includesFullSubtree
        }
        return (0...max(0, depth)).allSatisfy { chain.isIncluded(depth: $0) }
    }

    /**
     Check if any path in a region may be included.

     The check is conservative: It may return `true` for regions without any included paths.
     - Parameter path: The root of the region
     - Parameter depth: The number of levels below the path (`nil` for the full sub-tree)
     */
    public func includesAny(at path: Path, depth: Int?) -> Bool {
        let chain = chain(for: path)
        if chain.last.containsRule(excluding: false, withinDepth: depth) {
            return true
        }
        guard let depth else {
            return !chain.excludesFullSubtree
        }
        return (0...max(0, depth)).contains { chain.isIncluded(depth: $0) }
    }

    /**
     Remove all parts of a tree that are not included.

     Samples are only kept for included nodes.
     A node that is not included is kept without samples, if any of its descendants are kept.
     - Parameter tree: The tree to reduce
     - Parameter path: The path of the tree root
     - Parameter keepingEmptyNodes: Keep included nodes without samples, e.g. for trees containing only the structure of the data
     - Returns: The reduced tree, or `nil`, if no part of the tree remains
     */
    public func reduce(_ tree: any SampleTree, at path: Path = [], keepingEmptyNodes: Bool = false) -> (any SampleTree)? {
        var didRemove = false
        return reduce(tree, at: path, keepingEmptyNodes: keepingEmptyNodes, didRemove: &didRemove)
    }

    /**
     Remove all parts of a tree that are not included.

     Samples are only kept for included nodes.
     A node that is not included is kept without samples, if any of its descendants are kept.
     - Parameter tree: The tree to reduce
     - Parameter path: The path of the tree root
     - Parameter keepingEmptyNodes: Keep included nodes without samples, e.g. for trees containing only the structure of the data
     - Parameter didRemove: Set to `true`, if any samples or nodes were removed
     - Returns: The reduced tree, or `nil`, if no part of the tree remains
     */
    public func reduce(_ tree: any SampleTree, at path: Path = [], keepingEmptyNodes: Bool, didRemove: inout Bool) -> (any SampleTree)? {
        chain(for: path).reduce(tree, keepingEmptyNodes: keepingEmptyNodes, didRemove: &didRemove)
    }

    /**
     Collect the paths of all included nodes of a tree.
     - Parameter tree: The tree containing the nodes to check
     - Parameter path: The path of the tree root
     - Returns: The paths of all nodes in the tree that are included, regardless of their samples
     */
    public func includedNodes(in tree: any SampleTree, at path: Path = []) -> [Path] {
        var result: [Path] = []
        chain(for: path).collectIncludedNodes(in: tree, at: path, into: &result)
        return result
    }

    // MARK: Evaluation

    /**
     Get the rule nodes along a path, from the root to the node of the path.

     Missing nodes are replaced by empty nodes.
     */
    private func chain(for path: Path) -> RuleChain {
        var nodes = [self]
        for component in path {
            nodes.append(nodes[nodes.count - 1].children[component] ?? .init())
        }
        return RuleChain(nodes: nodes)
    }

    /**
     Check if the rules at this node decide about a path a number of levels below the node.
     - Returns: `true`, if included, `false` if excluded, `nil` if no rule applies
     */
    fileprivate func decision(depth: Int) -> Bool? {
        // Smaller depths take precedence, so only the first applicable rules are relevant
        let inclusionDepth = inclusions.first { $0.largerEqual(depth) }
        let exclusionDepth = exclusions.first { $0.largerEqual(depth) }
        switch (inclusionDepth, exclusionDepth) {
        case (nil, nil):
            return nil
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        case let (.some(inclusion), .some(exclusion)):
            // Equal depths are prevented when adding rules
            return inclusion < exclusion
        }
    }

    /// Indicate if the rules at this node include every level below it
    fileprivate var includesFullSubtree: Bool {
        exclusions.isEmpty && inclusions.contains(nil)
    }

    /// Indicate if the rules at this node exclude every level below it
    fileprivate var excludesFullSubtree: Bool {
        inclusions.isEmpty && exclusions.contains(nil)
    }

    /**
     Check if this node or any node below it within a depth has rules of a kind.
     - Parameter excluding: `true` to search for exclusions, `false` for inclusions
     - Parameter depth: The number of levels to search (`nil` for the full sub-tree)
     */
    fileprivate func containsRule(excluding: Bool, withinDepth depth: Int?) -> Bool {
        if !(excluding ? exclusions : inclusions).isEmpty {
            return true
        }
        if let depth, depth <= 0 {
            return false
        }
        let childDepth = depth.map { $0 - 1 }
        return children.values.contains { $0.containsRule(excluding: excluding, withinDepth: childDepth) }
    }
}

/**
 The rule nodes along a path, used to evaluate the rules for the path and the nodes below it.
 */
private struct RuleChain {

    /// The nodes from the root to the node of the path
    let nodes: [PathRules]

    /// The node of the path
    var last: PathRules {
        nodes[nodes.count - 1]
    }

    /**
     Decide if a node at a depth below the path is included.

     Traverses the nodes towards the root until a rule applies.
     */
    func isIncluded(depth: Int) -> Bool {
        var depth = depth
        for node in nodes.reversed() {
            if let decision = node.decision(depth: depth) {
                return decision
            }
            depth += 1
        }
        return false
    }

    /// Indicate if every level below the path is included, assuming no rules below the path
    var includesFullSubtree: Bool {
        nodes.last(where: { $0.hasRules })?.includesFullSubtree ?? false
    }

    /// Indicate if every level below the path is excluded, assuming no rules below the path
    var excludesFullSubtree: Bool {
        nodes.last(where: { $0.hasRules })?.excludesFullSubtree ?? true
    }

    /// Get the chain for a child of the path
    func child(_ component: PathComponent) -> RuleChain {
        RuleChain(nodes: nodes + [last.children[component] ?? .init()])
    }

    func reduce(_ tree: any SampleTree, keepingEmptyNodes: Bool, didRemove: inout Bool) -> (any SampleTree)? {
        // Without rules below, the rules above may decide about the complete sub-tree
        if last.children.isEmpty {
            if includesFullSubtree {
                if !keepingEmptyNodes && tree.samples.isEmpty && tree.children.isEmpty {
                    return nil
                }
                return tree
            }
            if excludesFullSubtree {
                if !tree.samples.isEmpty || !tree.children.isEmpty {
                    didRemove = true
                }
                return nil
            }
        }
        var children: [PathComponent : any SampleTree] = [:]
        for (component, child) in tree.children {
            if let reduced = self.child(component).reduce(child, keepingEmptyNodes: keepingEmptyNodes, didRemove: &didRemove) {
                children[component] = reduced
            } else if !child.samples.isEmpty || !child.children.isEmpty || keepingEmptyNodes {
                didRemove = true
            }
        }
        let isIncluded = isIncluded(depth: 0)
        if !isIncluded, !tree.samples.isEmpty {
            didRemove = true
        }
        let samples = isIncluded ? tree.samples : []
        guard !children.isEmpty || !samples.isEmpty || (isIncluded && keepingEmptyNodes) else {
            return nil
        }
        return ImmutableSampleTree(samples: samples, children: children)
    }

    func collectIncludedNodes(in tree: any SampleTree, at path: Path, into result: inout [Path]) {
        if isIncluded(depth: 0) {
            result.append(path)
        }
        for (component, child) in tree.children {
            self.child(component).collectIncludedNodes(in: child, at: path + [component], into: &result)
        }
    }
}

extension PathRules: CustomStringConvertible {

    public var description: String {
        "PathRules(\(numberOfNodes) nodes, \(totalNumberOfRules) rules)"
    }
}

extension PathRules: DebugConvertible {

    func described(indent: String) -> [String] {
        var lines: [String] = []
        if hasRules {
            lines.append("rules")
            for depth in inclusions {
                lines.append("- include(\(depth?.description ?? "nil"))")
            }
            for depth in exclusions {
                lines.append("- exclude(\(depth?.description ?? "nil"))")
            }
        }
        if !children.isEmpty {
            lines.append("children")
            for (name, child) in children.sorted(by: { $0.key < $1.key }) {
                lines.append(indent + name)
                lines.append(contentsOf: child.described(indent: indent).map { indent + indent + $0 })
            }
        }
        return lines
    }
}

private extension Array where Element == Int? {

    /// Insert a depth into the sorted array, if it is not already present
    mutating func insertSorted(_ depth: Int?) {
        guard !contains(depth) else {
            return
        }
        let index = firstIndex { depth < $0 } ?? endIndex
        insert(depth, at: index)
    }
}
