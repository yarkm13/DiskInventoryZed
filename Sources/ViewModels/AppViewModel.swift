// Disk Inventory Zed — a modern, fast, native disk usage visualizer
//
// Copyright (C) 2026 Matt Ivan
// Licensed under GPL-3.0-or-later.

import AppKit
import Foundation
import SwiftUI

@MainActor
struct UserSettings {
    private static let defaults = UserDefaults.standard

    static var lastScanPath: String? {
        get { defaults.string(forKey: "lastScanPath") }
        set { defaults.set(newValue, forKey: "lastScanPath") }
    }

    static var defaultViewMode: AppViewModel.ViewMode {
        get {
            let rawValue = defaults.string(forKey: "defaultViewMode") ?? AppViewModel.ViewMode.treemap.rawValue
            return AppViewModel.ViewMode(rawValue: rawValue) ?? .treemap
        }
        set { defaults.set(newValue.rawValue, forKey: "defaultViewMode") }
    }

    static var defaultSortOrder: AppViewModel.SortOrder {
        get {
            let rawValue = defaults.string(forKey: "defaultSortOrder") ?? AppViewModel.SortOrder.sizeDescending.rawValue
            return AppViewModel.SortOrder(rawValue: rawValue) ?? .sizeDescending
        }
        set { defaults.set(newValue.rawValue, forKey: "defaultSortOrder") }
    }

    static var skipDeveloperFolders: Bool {
        get { defaults.object(forKey: "skipDeveloperFolders") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "skipDeveloperFolders") }
    }

    static var sizeThreshold: Int64 {
        get { defaults.object(forKey: "sizeThreshold") as? Int64 ?? 0 }
        set { defaults.set(newValue, forKey: "sizeThreshold") }
    }

    static var showHiddenFiles: Bool {
        get { defaults.object(forKey: "showHiddenFiles") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "showHiddenFiles") }
    }

    static var showPackageContents: Bool {
        get { defaults.object(forKey: "showPackageContents") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showPackageContents") }
    }

    static var followSymlinks: Bool {
        get { defaults.object(forKey: "followSymlinks") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "followSymlinks") }
    }
}

struct ExtensionStat: Identifiable, Hashable {
    var id: String { ext }
    let ext: String
    let totalSize: Int64
    let fileCount: Int

    var color: Color {
        FileTypeColors.color(forExtension: ext)
    }
}

struct DuplicateCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let fileSize: Int64
    let files: [FileNode]

    var displayName: String {
        let names = Set(files.map { $0.displayName.lowercased() })
        if names.count == 1, let name = files.first?.displayName {
            return name
        }
        return "\(files.count) same-sized files"
    }

    var potentialSavings: Int64 {
        files.dropFirst().reduce(Int64(0)) { $0 + $1.allocatedSize }
    }
}

@MainActor
final class AppViewModel: ObservableObject {
    private let catalog: CleanupCatalog?
    private(set) var cleanupResolver: CleanupResolver?
    @Published private(set) var rootNode: FileNode? {
        didSet {
            cleanupResolver = rootNode.map { CleanupResolver(root: $0, catalog: catalog) }
        }
    }
    @Published private var selectedPalette: ColorPalette = .fileType
    var colorPalette: ColorPalette {
        get { selectedPalette }
        set { selectedPalette = guidanceAvailable ? newValue : .fileType }
    }

    var guidanceAvailable: Bool { catalog != nil }

    func cleanupMetadata(for node: FileNode) -> CleanupMetadata? {
        cleanupResolver?.metadata(for: node)
    }

    /// The guidance cursor for a chart's root node, only while guidance colors are shown.
    func chartCursor(for node: FileNode) -> CleanupCursor? {
        colorPalette == .cleanupGuidance ? cleanupResolver?.cursor(for: node) : nil
    }

    @Published private(set) var currentNode: FileNode?
    @Published var selectedNode: FileNode?
    @Published private(set) var breadcrumb: [FileNode] = []
    @Published private(set) var isScanning = false
    // Scan progress counts visited entries. The inventory includes every node in the committed tree.
    var totalFiles: Int { rootNode?.totalFileCount ?? 0 }
    var totalDirectories: Int { rootNode?.totalDirectoryCount ?? 0 }
    @Published private(set) var scanProgressFiles = 0
    @Published private(set) var scanProgressDirectories = 0
    @Published private(set) var scanProgressUnreadableItems = 0
    @Published private(set) var scanDuration: TimeInterval = 0
    @Published private(set) var scanStatusPath = ""
    @Published private(set) var scanDiagnostics = ScanDiagnostics.empty
    @Published var errorMessage: String?
    @Published var showError = false
    @Published var viewMode: ViewMode = UserSettings.defaultViewMode {
        didSet { UserSettings.defaultViewMode = viewMode }
    }
    @Published var sortOrder: SortOrder = UserSettings.defaultSortOrder {
        didSet { UserSettings.defaultSortOrder = sortOrder }
    }
    @Published var searchQuery = "" {
        didSet { scheduleSearch() }
    }
    @Published var searchScope: SearchScope = .entireScan {
        didSet { scheduleSearch() }
    }
    @Published private(set) var searchResults: [FileNode] = []
    @Published private(set) var extensionStats: [ExtensionStat] = []
    @Published var selectedExtension: String?
    @Published var selectedCategory: CleanupCategory?
    @Published var sizeThreshold: Int64 = UserSettings.sizeThreshold {
        didSet { UserSettings.sizeThreshold = sizeThreshold }
    }
    @Published var skipDeveloperFolders = UserSettings.skipDeveloperFolders {
        didSet { UserSettings.skipDeveloperFolders = skipDeveloperFolders }
    }
    @Published var showHiddenFiles = UserSettings.showHiddenFiles {
        didSet { UserSettings.showHiddenFiles = showHiddenFiles }
    }
    @Published var showPackageContents = UserSettings.showPackageContents {
        didSet { UserSettings.showPackageContents = showPackageContents }
    }
    @Published var followSymlinks = UserSettings.followSymlinks {
        didSet { UserSettings.followSymlinks = followSymlinks }
    }
    @Published private(set) var largestFiles: [FileNode] = []
    @Published private(set) var oldLargeFiles: [FileNode] = []
    @Published private(set) var duplicateCandidates: [DuplicateCandidate] = []
    @Published private(set) var verifiedDuplicates: [VerifiedDuplicateGroup] = []
    @Published private(set) var duplicateVerificationProgress: DuplicateVerificationProgress?
    @Published private(set) var duplicateVerificationUnreadablePaths: [String] = []
    @Published private(set) var didVerifyDuplicates = false
    @Published private(set) var isAnalyzing = false
    @Published private(set) var pendingTrashNode: FileNode?
    @Published private(set) var scanComparison: ScanComparison?
    @Published private(set) var isComparingSnapshot = false
    /// Increases every time a new tree is committed (finished scan or successful Trash edit).
    /// It identifies the displayed snapshot even when the root ID stays the same.
    @Published private(set) var treeRevision = 0

    private let trashItem: (URL) throws -> Void
    private var navigationStack: [FileNode] = []
    private var navigationIndex = -1
    private var activeScanID: UUID?
    private var scanTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Error>?
    private var searchTask: Task<Void, Never>?
    private var duplicateVerificationTask: Task<Void, Never>?
    private var comparisonTask: Task<Void, Never>?
    private var searchIndex: [SearchIndexEntry] = []

    init(
        catalog: CleanupCatalog? = .bundled,
        trashItem: @escaping (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) {
        self.catalog = catalog
        self.trashItem = trashItem
    }

    var canNavigateBack: Bool { navigationIndex > 0 }
    var canNavigateForward: Bool { navigationIndex >= 0 && navigationIndex < navigationStack.count - 1 }

    enum ViewMode: String, CaseIterable {
        case treemap = "Treemap"
        case sunburst = "Sunburst"
        case list = "List"

        var icon: String {
            switch self {
            case .treemap: return "square.grid.2x2"
            case .sunburst: return "circle.dashed"
            case .list: return "list.bullet"
            }
        }
    }

    enum SortOrder: String, CaseIterable {
        case sizeDescending = "Size (Large First)"
        case sizeAscending = "Size (Small First)"
        case nameAscending = "Name (A-Z)"
        case nameDescending = "Name (Z-A)"

        var icon: String {
            switch self {
            case .sizeDescending: return "arrow.down"
            case .sizeAscending: return "arrow.up"
            case .nameAscending: return "textformat.abc"
            case .nameDescending: return "textformat.abc.dottedunderline"
            }
        }
    }

    enum SearchScope: String, CaseIterable {
        case entireScan = "Entire Scan"
        case currentFolder = "Current Folder"
    }

    var filteredChildren: [FileNode] {
        guard let node = currentNode else { return [] }
        let candidates = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? node.children
            : searchResults

        let filtered = candidates.filter { candidate in
            if sizeThreshold > 0 && candidate.size < sizeThreshold { return false }
            if let selectedExtension {
                return candidate.extension?.lowercased() == selectedExtension.lowercased()
            }
            return true
        }

        switch sortOrder {
        case .sizeDescending:
            return filtered.sorted {
                $0.size == $1.size
                    ? $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
                    : $0.size > $1.size
            }
        case .sizeAscending:
            return filtered.sorted {
                $0.size == $1.size
                    ? $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
                    : $0.size < $1.size
            }
        case .nameAscending:
            return filtered.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
        case .nameDescending:
            return filtered.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedDescending
            }
        }
    }

    func scan(url: URL) {
        scanTask?.cancel()
        analysisTask?.cancel()
        searchTask?.cancel()
        duplicateVerificationTask?.cancel()
        comparisonTask?.cancel()

        let scanID = UUID()
        activeScanID = scanID
        isScanning = true
        scanProgressFiles = 0
        scanProgressDirectories = 0
        scanProgressUnreadableItems = 0
        scanStatusPath = url.path
        errorMessage = nil
        showError = false
        duplicateVerificationProgress = nil
        isAnalyzing = false
        pendingTrashNode = nil
        isComparingSnapshot = false

        let options = ScanOptions(
            skipDeveloperFolders: skipDeveloperFolders,
            showHiddenFiles: showHiddenFiles,
            showPackageContents: showPackageContents,
            followSymlinks: followSymlinks
        )

        scanTask = Task { [weak self] in
            guard let self else { return }
            let scanner = DiskScanner()

            do {
                let result = try await scanner.scan(url: url, options: options) { [weak self] snapshot in
                    guard let self, self.activeScanID == scanID else { return }
                    self.scanProgressFiles = snapshot.files
                    self.scanProgressDirectories = snapshot.directories
                    self.scanProgressUnreadableItems = snapshot.unreadableItems
                    self.scanStatusPath = snapshot.currentPath
                }

                try Task.checkCancellation()
                guard self.activeScanID == scanID else { return }

                UserSettings.lastScanPath = url.path
                self.scanDuration = result.duration
                self.scanDiagnostics = result.diagnostics
                self.scanStatusPath = result.root.path
                self.isScanning = false
                self.scanProgressFiles = 0
                self.scanProgressDirectories = 0
                self.scanProgressUnreadableItems = 0
                self.commitTree(result.root, afterRemoving: nil)
            } catch is CancellationError {
                if self.activeScanID == scanID {
                    self.isScanning = false
                    self.resetScanProgress()
                }
            } catch {
                guard self.activeScanID == scanID else { return }
                self.isScanning = false
                self.resetScanProgress()
                self.errorMessage = error.localizedDescription
                self.showError = true
            }
        }
    }

    func cancelScan() {
        activeScanID = nil
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        resetScanProgress()
    }

    func rescan() {
        if let rootNode {
            scan(url: rootNode.url)
        }
    }

    func navigateTo(node: FileNode) {
        guard node.isDirectory else {
            selectedNode = node
            return
        }

        if navigationIndex < navigationStack.count - 1 {
            navigationStack.removeSubrange((navigationIndex + 1)...)
        }
        if navigationStack.last?.id != node.id {
            navigationStack.append(node)
            navigationIndex = navigationStack.count - 1
        }
        setCurrentNode(node)
    }

    func navigateBack() {
        guard canNavigateBack else { return }
        navigationIndex -= 1
        setCurrentNode(navigationStack[navigationIndex])
    }

    func navigateForward() {
        guard canNavigateForward else { return }
        navigationIndex += 1
        setCurrentNode(navigationStack[navigationIndex])
    }

    func navigateUp() {
        guard breadcrumb.count > 1 else { return }
        navigateTo(node: breadcrumb[breadcrumb.count - 2])
    }

    func navigateToRoot() {
        if let rootNode {
            navigateTo(node: rootNode)
        }
    }

    func focus(node: FileNode) {
        guard let rootNode,
              let path = rootNode.path(to: node.id) else {
            selectedNode = node
            return
        }

        if node.isDirectory {
            navigateTo(node: node)
            return
        }

        let parent = path.dropLast().last ?? rootNode
        navigateTo(node: parent)
        selectedNode = node
    }

    func revealInFinder(node: FileNode) {
        NSWorkspace.shared.selectFile(node.url.path, inFileViewerRootedAtPath: "")
    }

    func openContainingFolder(node: FileNode) {
        NSWorkspace.shared.open(node.url.deletingLastPathComponent())
    }

    func openFile(node: FileNode) {
        NSWorkspace.shared.open(node.url)
    }

    func moveToTrash(node: FileNode) {
        guard !isScanning else { return }
        if let safetyError = cleanupSafetyError(for: node) {
            presentError(safetyError)
            return
        }
        guard belongsToCurrentSnapshot(node) else {
            presentError(Self.staleItemMessage)
            return
        }

        pendingTrashNode = node
    }

    func cancelMoveToTrash() {
        pendingTrashNode = nil
    }

    func confirmMoveToTrash() {
        guard !isScanning, let node = pendingTrashNode else { return }
        pendingTrashNode = nil
        if let safetyError = cleanupSafetyError(for: node) {
            presentError(safetyError)
            return
        }
        guard let oldRoot = rootNode, belongsToCurrentSnapshot(node) else {
            presentError(Self.staleItemMessage)
            return
        }

        do {
            try trashItem(node.url)
        } catch {
            presentError("Failed to move to Trash: \(error.localizedDescription)")
            return
        }

        commitTree(oldRoot.removingDescendant(withID: node.id), afterRemoving: node.id)
    }

    private static let staleItemMessage = "The item changed since the confirmation was requested. Try again."

    /// The node must be the very object in the displayed tree, not just share an ID with it.
    private func belongsToCurrentSnapshot(_ node: FileNode) -> Bool {
        rootNode?.findChild(withID: node.id) === node
    }

    /// Shows a fixture without scanning and lets tests await its analysis.
    @discardableResult
    func loadSnapshotForTesting(root: FileNode) -> Task<Void, Error>? {
        commitTree(root, afterRemoving: nil)
        return analysisTask
    }

    /// The single place where a new tree becomes the displayed snapshot.
    /// With `removedID == nil` (a finished scan) navigation starts over at the root. After a Trash
    /// edit the current folder, history and selection are rebound to the new tree instead.
    private func commitTree(_ newRoot: FileNode, afterRemoving removedID: String?) {
        analysisTask?.cancel()
        analysisTask = nil
        searchTask?.cancel()
        searchTask = nil
        duplicateVerificationTask?.cancel()
        duplicateVerificationTask = nil
        comparisonTask?.cancel()
        comparisonTask = nil

        let oldBreadcrumb = breadcrumb
        let oldStack = navigationStack
        let oldIndex = navigationIndex
        let oldSelection = selectedNode

        func reboundNode(_ id: String) -> FileNode? {
            if let removedID, id == removedID || id.hasPrefix(removedID.hasSuffix("/") ? removedID : removedID + "/") {
                return nil
            }
            return newRoot.findChild(withID: id)
        }

        treeRevision += 1
        rootNode = newRoot

        if removedID == nil {
            currentNode = newRoot
            selectedNode = nil
            breadcrumb = [newRoot]
            navigationStack = [newRoot]
            navigationIndex = 0
        } else {
            // Nearest surviving folder: the deepest breadcrumb entry that still exists.
            let current = oldBreadcrumb.reversed().lazy.compactMap { reboundNode($0.id) }.first ?? newRoot
            currentNode = current
            breadcrumb = newRoot.path(to: current.id) ?? [newRoot]
            selectedNode = oldSelection.flatMap { reboundNode($0.id) }

            var stack: [FileNode] = []
            var index = -1
            for (position, entry) in oldStack.enumerated() {
                if let node = reboundNode(entry.id), stack.last?.id != node.id {
                    stack.append(node)
                }
                if position == oldIndex { index = stack.count - 1 }
            }
            if index < 0 || stack[index].id != current.id {
                stack = index >= 0 ? Array(stack[0...index]) : []
                if stack.last?.id != current.id { stack.append(current) }
                index = stack.count - 1
            }
            navigationStack = stack
            navigationIndex = index
        }

        searchResults = []
        extensionStats = []
        largestFiles = []
        oldLargeFiles = []
        duplicateCandidates = []
        verifiedDuplicates = []
        duplicateVerificationProgress = nil
        duplicateVerificationUnreadablePaths = []
        didVerifyDuplicates = false
        searchIndex = []
        scanComparison = nil
        isComparingSnapshot = false
        startAnalysis(for: newRoot, revision: treeRevision)
    }

    func verifyDuplicateCandidates() {
        duplicateVerificationTask?.cancel()
        guard !duplicateCandidates.isEmpty else {
            verifiedDuplicates = []
            duplicateVerificationUnreadablePaths = []
            duplicateVerificationProgress = nil
            didVerifyDuplicates = true
            return
        }

        let candidates = duplicateCandidates
        let revision = treeRevision
        didVerifyDuplicates = false
        verifiedDuplicates = []
        duplicateVerificationUnreadablePaths = []
        duplicateVerificationProgress = DuplicateVerificationProgress(
            phase: .sampling,
            completedFiles: 0,
            totalFiles: candidates.reduce(0) { $0 + $1.files.count },
            currentPath: ""
        )

        duplicateVerificationTask = Task { [weak self] in
            do {
                let result = try await DuplicateVerifier.verify(candidates: candidates) { [weak self] progress in
                    guard let self, self.treeRevision == revision else { return }
                    self.duplicateVerificationProgress = progress
                }
                try Task.checkCancellation()
                guard let self, self.treeRevision == revision else { return }
                self.verifiedDuplicates = result.groups
                self.duplicateVerificationUnreadablePaths = result.unreadablePaths
                self.duplicateVerificationProgress = nil
                self.didVerifyDuplicates = true
            } catch is CancellationError {
                guard let self, self.treeRevision == revision else { return }
                self.duplicateVerificationProgress = nil
            } catch {
                guard let self, self.treeRevision == revision else { return }
                self.duplicateVerificationProgress = nil
                self.presentError("Duplicate verification failed: \(error.localizedDescription)")
            }
        }
    }

    func cancelDuplicateVerification() {
        duplicateVerificationTask?.cancel()
        duplicateVerificationTask = nil
        duplicateVerificationProgress = nil
    }

    func compareWithSnapshot(at url: URL) {
        comparisonTask?.cancel()
        guard let rootNode else { return }
        let revision = treeRevision
        isComparingSnapshot = true
        scanComparison = nil

        comparisonTask = Task { [weak self] in
            do {
                let comparison = try await Task.detached(priority: .userInitiated) {
                    let snapshot = try ScanExporter.importSnapshot(from: url)
                    return try ScanSnapshotComparator.compare(current: rootNode, with: snapshot)
                }.value

                try Task.checkCancellation()
                guard let self, self.treeRevision == revision else { return }
                self.scanComparison = comparison
                self.isComparingSnapshot = false
            } catch is CancellationError {
                guard let self, self.treeRevision == revision else { return }
                self.isComparingSnapshot = false
            } catch {
                guard let self, self.treeRevision == revision else { return }
                self.isComparingSnapshot = false
                self.presentError("Failed to compare snapshot: \(error.localizedDescription)")
            }
        }
    }

    func clearComparison() {
        comparisonTask?.cancel()
        comparisonTask = nil
        scanComparison = nil
        isComparingSnapshot = false
    }

    func exportScanData(to url: URL) {
        guard let rootNode else { return }
        let diagnostics = scanDiagnostics

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try ScanExporter.exportJSON(root: rootNode, diagnostics: diagnostics, to: url)
                }.value
            } catch {
                self.errorMessage = "Failed to export JSON: \(error.localizedDescription)"
                self.showError = true
            }
        }
    }

    func exportCSV(to url: URL) {
        guard let rootNode else { return }

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try ScanExporter.exportCSV(root: rootNode, to: url)
                }.value
            } catch {
                self.errorMessage = "Failed to export CSV: \(error.localizedDescription)"
                self.showError = true
            }
        }
    }

    func restoreLastScan() {
        guard let path = UserSettings.lastScanPath,
              FileManager.default.fileExists(atPath: path) else {
            return
        }
        scan(url: URL(fileURLWithPath: path))
    }

    private func setCurrentNode(_ node: FileNode) {
        currentNode = node
        selectedNode = nil
        breadcrumb = rootNode?.path(to: node.id) ?? [node]
        scheduleSearch()
    }

    private func startAnalysis(for root: FileNode, revision: Int) {
        analysisTask?.cancel()
        isAnalyzing = true

        analysisTask = Task(priority: .userInitiated) { [weak self] in
            let analysis = try await Self.analyze(root: root)

            guard let self,
                  !Task.isCancelled,
                  self.treeRevision == revision else {
                return
            }

            self.extensionStats = analysis.extensions.map {
                ExtensionStat(ext: $0.ext, totalSize: $0.totalSize, fileCount: $0.fileCount)
            }
            self.largestFiles = analysis.largestFiles
            self.oldLargeFiles = analysis.oldLargeFiles
            self.duplicateCandidates = analysis.duplicateCandidates
            self.searchIndex = analysis.searchIndex
            self.isAnalyzing = false
            self.scheduleSearch()
        }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            return
        }

        let index = searchIndex
        let revision = treeRevision
        let scopePath = searchScope == .currentFolder ? (currentNode?.path ?? "") : ""
        searchTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 150_000_000)
                try Task.checkCancellation()
            } catch {
                return
            }

            let normalizedQuery = query.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            let matches = await Task.detached(priority: .userInitiated) {
                var results: [FileNode] = []
                results.reserveCapacity(200)

                for entry in index {
                    if Task.isCancelled { return results }
                    let isInScope = scopePath.isEmpty ||
                        entry.path == scopePath ||
                        entry.path.hasPrefix(scopePath.hasSuffix("/") ? scopePath : scopePath + "/")
                    if isInScope &&
                       (entry.searchableName.contains(normalizedQuery) ||
                        entry.searchablePath.contains(normalizedQuery)) {
                        results.append(entry.node)
                        if results.count == 2_000 { break }
                    }
                }
                return results
            }.value

            guard let self,
                  !Task.isCancelled,
                  self.treeRevision == revision,
                  self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else {
                return
            }
            self.searchResults = matches
        }
    }

    // Run off the main actor in the caller's task so a new revision cancels the work itself.
    nonisolated private static func analyze(root: FileNode) async throws -> ScanAnalysis {
        try Task.checkCancellation()
        var steps = 0
        func checkCancellationPeriodically() throws {
            steps += 1
            if steps.isMultiple(of: 1_024) { try Task.checkCancellation() }
        }
        func largerFirst(_ lhs: FileNode, _ rhs: FileNode) throws -> Bool {
            try checkCancellationPeriodically()
            return lhs.size > rhs.size
        }

        var extensions: [String: ExtensionAggregate] = [:]
        var files: [FileNode] = []
        var searchIndex: [SearchIndexEntry] = []
        var duplicateGroups: [String: [FileNode]] = [:]
        let oldFileCutoff = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? .distantPast

        var stack = [root]
        while let node = stack.popLast() {
            try checkCancellationPeriodically()
            searchIndex.append(SearchIndexEntry(
                node: node,
                path: node.path,
                searchableName: node.displayName.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                ),
                searchablePath: node.path.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                )
            ))

            if node.isDirectory {
                stack.append(contentsOf: node.children)
                continue
            }

            files.append(node)
            let ext = (node.extension?.lowercased()).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
            var aggregate = extensions[ext] ?? ExtensionAggregate(ext: ext, totalSize: 0, fileCount: 0)
            aggregate.totalSize += node.size
            aggregate.fileCount += 1
            extensions[ext] = aggregate

            if node.kind == .file,
               node.logicalSize >= 10_000_000,
               !node.isHardLinkDuplicate {
                let key = String(node.logicalSize)
                duplicateGroups[key, default: []].append(node)
            }
        }

        try Task.checkCancellation()
        let largestFiles = try files.sorted(by: largerFirst).prefix(100)
        let oldLargeFiles = try files
            .filter {
                try checkCancellationPeriodically()
                return $0.size >= 100_000_000 &&
                    ($0.modificationDate ?? .distantFuture) < oldFileCutoff
            }
            .sorted(by: largerFirst)
            .prefix(100)

        try Task.checkCancellation()
        let candidates = try duplicateGroups.compactMap { key, matches -> DuplicateCandidate? in
            try checkCancellationPeriodically()
            guard matches.count > 1, let first = matches.first else { return nil }
            return DuplicateCandidate(
                id: key,
                fileSize: first.logicalSize,
                files: try matches.sorted {
                    try checkCancellationPeriodically()
                    return $0.path < $1.path
                }
            )
        }
        .sorted {
            try checkCancellationPeriodically()
            return $0.potentialSavings > $1.potentialSavings
        }
        .prefix(500)

        return ScanAnalysis(
            extensions: try extensions.values.sorted {
                try checkCancellationPeriodically()
                return $0.totalSize > $1.totalSize
            },
            largestFiles: Array(largestFiles),
            oldLargeFiles: Array(oldLargeFiles),
            duplicateCandidates: Array(candidates),
            searchIndex: searchIndex
        )
    }

    private func presentError(_ message: String) {
        errorMessage = message
        showError = true
    }

    private func resetScanProgress() {
        scanProgressFiles = 0
        scanProgressDirectories = 0
        scanProgressUnreadableItems = 0
        scanStatusPath = rootNode?.path ?? ""
    }

    private func cleanupSafetyError(for node: FileNode) -> String? {
        guard let rootNode else { return "There is no active scan." }
        guard node.id != rootNode.id else {
            return "The root of the current scan cannot be moved to Trash."
        }

        let path = node.url.standardizedFileURL.path
        let protectedPaths: Set<String> = [
            "/",
            "/Applications",
            "/Library",
            "/System",
            "/Users",
            "/bin",
            "/cores",
            "/dev",
            "/etc",
            "/private",
            "/sbin",
            "/tmp",
            "/usr",
            "/var",
            FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        ]
        let protectedPrefixes = [
            "/System/",
            "/bin/",
            "/cores/",
            "/dev/",
            "/etc/",
            "/private/",
            "/sbin/",
            "/usr/",
            "/var/"
        ]
        if protectedPaths.contains(path) ||
           protectedPrefixes.contains(where: { path.hasPrefix($0) }) {
            return "Disk Inventory Zed will not move this protected system location to Trash."
        }
        guard FileManager.default.fileExists(atPath: path) else {
            return "The item no longer exists. Rescan the location to refresh the view."
        }
        return nil
    }
}

private struct ExtensionAggregate: Sendable {
    let ext: String
    var totalSize: Int64
    var fileCount: Int
}

private struct SearchIndexEntry: Sendable {
    let node: FileNode
    let path: String
    let searchableName: String
    let searchablePath: String
}

private struct ScanAnalysis: Sendable {
    let extensions: [ExtensionAggregate]
    let largestFiles: [FileNode]
    let oldLargeFiles: [FileNode]
    let duplicateCandidates: [DuplicateCandidate]
    let searchIndex: [SearchIndexEntry]
}
