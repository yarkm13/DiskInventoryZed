// Disk Inventory Zed
// Licensed under GPL-3.0-or-later.

import Foundation

/// Shared by the UI and read-only inventory queries. No display settings
/// participate in classification.
struct CleanupMetadata: Equatable, Sendable {
    let category: CleanupCategory
    let ruleID: String?
    let inheritedFrom: String?
    let reason: String
    let consequence: String

    var inherited: Bool { inheritedFrom != nil }
}

struct CleanupResolver: Sendable {
    let root: FileNode
    private let catalog: CleanupCatalog?
    private let homePrefix: String

    var catalogVersion: Int? { catalog?.version }

    init(
        root: FileNode,
        catalog: CleanupCatalog? = .bundled,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.root = root
        self.catalog = catalog
        homePrefix = home.path == "/" ? "/" : home.path + "/"
    }

    func metadata(for node: FileNode) -> CleanupMetadata? {
        cursor(for: node)?.metadata
    }

    /// For an isolated selection or the entry to a zoomed subtree. Follow
    /// scanner IDs down actual child edges, never searching unrelated subtrees.
    func cursor(for target: FileNode) -> CleanupCursor? {
        guard let catalog else { return nil }
        var cursor = CleanupCursor(node: root, catalog: catalog, homePrefix: homePrefix, parent: nil)
        while cursor.node !== target {
            guard let next = cursor.node.children.first(where: { child in
                if child === target { return true }
                guard !child.children.isEmpty, target.id.hasPrefix(child.id) else { return false }
                return target.id.dropFirst(child.id.count).first == "/"
            }) else { return nil }
            cursor = cursor.child(next)
        }
        return cursor
    }
}

/// A traversal carries only the current match and its origin. No additional
/// storage on FileNode, reverse links, or per-node cache is needed.
struct CleanupCursor: Sendable {
    let node: FileNode
    private let catalog: CleanupCatalog
    private let homePrefix: String
    private let rule: CleanupRule?
    private let origin: FileNode?
    private let throughLink: Bool

    var category: CleanupCategory { rule?.category ?? .unknown }

    var metadata: CleanupMetadata {
        CleanupMetadata(
            category: category,
            ruleID: rule?.id,
            inheritedFrom: origin === node ? nil : origin?.displayName,
            reason: rule?.reason ?? "No reliable rule matched the available scan information.",
            consequence: rule?.consequence ?? "Check the contents and your backups before removing anything."
        )
    }

    /// Pass an immediate child from node.children. Resolve the parent once
    /// before entering its children, including when the parent is the scan root.
    func child(_ child: FileNode) -> CleanupCursor {
        CleanupCursor(node: child, catalog: catalog, homePrefix: homePrefix, parent: self)
    }

    fileprivate init(node: FileNode, catalog: CleanupCatalog, homePrefix: String, parent: CleanupCursor?) {
        self.node = node
        self.catalog = catalog
        self.homePrefix = homePrefix
        throughLink = node.isSymbolicLink || node.kind == .symbolicLink || parent?.throughLink == true
        if let inherited = parent?.rule, inherited.scope == .subtree {
            rule = inherited
            origin = parent?.origin
        } else {
            rule = throughLink ? nil : catalog.rules.first {
                $0.matches(node, parent: parent?.node, homePrefix: homePrefix)
            }
            origin = rule == nil ? nil : node
        }
    }
}

private extension CleanupRule {
    func matches(_ node: FileNode, parent: FileNode?, homePrefix: String) -> Bool {
        switch kind {
        case .directory: guard node.isDirectory && !node.isPackage else { return false }
        case .file: guard node.kind == .file && !node.isPackage && !node.isUnreadable else { return false }
        case .package: guard node.isPackage else { return false }
        }

        switch match {
        case .homePath(let path, let name):
            return node.name == name && node.path == homePrefix + path
        case .name(let name, let siblingFile):
            guard node.name == name else { return false }
            // Only a literal name match (at most once per directory) can
            // trigger a sibling scan. Excluded and linked markers don't count.
            guard let siblingFile else { return true }
            return parent?.children.contains {
                $0.name == siblingFile && $0.kind == .file && !$0.isSymbolicLink && !$0.isUnreadable
            } == true
        case .suffix(let ext, let directory):
            let actual = node.extension ?? (node.isPackage ? node.url.pathExtension : "")
            guard actual.lowercased() == ext else { return false }
            guard let directory else { return true }
            return node.path == homePrefix + directory + "/" + node.name
        }
    }
}
