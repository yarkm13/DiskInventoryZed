import Foundation
import XCTest
@testable import DiskInventoryZed

/// The fixture files are real for the safety checks. The Trash operation is simulated.
@MainActor
final class TrashRefreshTests: XCTestCase {
    private struct TrashFailure: LocalizedError {
        var errorDescription: String? { "simulated failure" }
    }

    private struct Fixture {
        let directory: URL
        let root: FileNode
        let a: FileNode
        let b: FileNode
        let c: FileNode
        let f1: FileNode
        let f2: FileNode
        let a1: FileNode
        let c1: FileNode
        let hardLink: FileNode
    }

    private var fixtureDirectory: URL?
    private var trashedURLs: [URL] = []

    override func tearDown() async throws {
        if let fixtureDirectory {
            try? FileManager.default.removeItem(at: fixtureDirectory)
        }
        fixtureDirectory = nil
        trashedURLs = []
        try await super.tearDown()
    }

    // MARK: - Fixture

    /// Temporary folders under /var are protected from Trash, so the fixture lives in the build folder.
    private func makeFixture() throws -> Fixture {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = packageRoot
            .appendingPathComponent(".build", isDirectory: true)
            .appendingPathComponent("TrashRefreshTests-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        fixtureDirectory = directory

        let manager = FileManager.default
        for folder in ["A/B", "C"] {
            try manager.createDirectory(
                at: directory.appendingPathComponent(folder, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        for file in ["A/B/f1.bin", "A/B/f2.bin", "A/a1.bin", "C/c1.bin", "C/link.bin"] {
            try Data("x".utf8).write(to: directory.appendingPathComponent(file))
        }

        func file(_ relative: String, logical: Int64, allocated: Int64, hardLink: Bool = false) -> FileNode {
            let url = directory.appendingPathComponent(relative)
            return FileNode(
                url: url,
                name: url.lastPathComponent,
                kind: .file,
                extension: url.pathExtension,
                logicalSize: logical,
                allocatedSize: allocated,
                isHardLinkDuplicate: hardLink
            )
        }

        func folder(_ relative: String, _ children: [FileNode]) -> FileNode {
            let url = relative.isEmpty ? directory : directory.appendingPathComponent(relative, isDirectory: true)
            let sorted = children.sorted(by: FileNode.scannerOrder)
            return FileNode(
                url: url,
                name: url.lastPathComponent,
                kind: .directory,
                logicalSize: sorted.reduce(0) { $0 + $1.logicalSize },
                allocatedSize: sorted.reduce(0) { $0 + $1.allocatedSize },
                children: sorted
            )
        }

        let f1 = file("A/B/f1.bin", logical: 100, allocated: 4_096)
        let f2 = file("A/B/f2.bin", logical: 50, allocated: 2_048)
        let b = folder("A/B", [f1, f2])
        let a1 = file("A/a1.bin", logical: 30, allocated: 3_000)
        let a = folder("A", [b, a1])
        let c1 = file("C/c1.bin", logical: 500, allocated: 8_192)
        let hardLink = file("C/link.bin", logical: 500, allocated: 0, hardLink: true)
        let c = folder("C", [c1, hardLink])
        let root = folder("", [a, c])

        return Fixture(
            directory: directory,
            root: root,
            a: a,
            b: b,
            c: c,
            f1: f1,
            f2: f2,
            a1: a1,
            c1: c1,
            hardLink: hardLink
        )
    }

    private func makeViewModel(failing: Bool = false) -> AppViewModel {
        AppViewModel(trashItem: { [weak self] url in
            if failing { throw TrashFailure() }
            self?.trashedURLs.append(url)
        })
    }

    private func trash(_ node: FileNode, in viewModel: AppViewModel) {
        viewModel.moveToTrash(node: node)
        XCTAssertTrue(viewModel.pendingTrashNode === node, "confirmation was not requested for \(node.name)")
        viewModel.confirmMoveToTrash()
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        _ description: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for \(description)", file: file, line: line)
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func waitForAnalysis(_ viewModel: AppViewModel) async throws {
        try await waitUntil("analysis") { !viewModel.isAnalyzing && !viewModel.largestFiles.isEmpty }
    }

    // MARK: - Tests

    func testSuccessfulTrashUpdatesTheDisplayedSnapshot() async throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        viewModel.loadSnapshotForTesting(root: fx.root)
        try await waitForAnalysis(viewModel)
        viewModel.navigateTo(node: fx.a)
        viewModel.navigateTo(node: fx.b)
        viewModel.selectedNode = fx.f2
        let revision = viewModel.treeRevision
        let files = viewModel.totalFiles
        let directories = viewModel.totalDirectories

        trash(fx.f1, in: viewModel)

        XCTAssertEqual(trashedURLs, [fx.f1.url])
        XCTAssertFalse(viewModel.isScanning)
        XCTAssertNil(viewModel.pendingTrashNode)
        XCTAssertFalse(viewModel.showError)
        XCTAssertEqual(viewModel.treeRevision, revision + 1)
        XCTAssertEqual(viewModel.totalFiles, files - 1)
        XCTAssertEqual(viewModel.totalDirectories, directories)

        let root = try XCTUnwrap(viewModel.rootNode)
        XCTAssertFalse(root === fx.root)
        XCTAssertEqual(root.allocatedSize, fx.root.allocatedSize - 4_096)
        XCTAssertEqual(root.logicalSize, fx.root.logicalSize - 100)
        XCTAssertNil(root.findChild(withID: fx.f1.id))

        // The user stays in the same folder, now taken from the new tree.
        let current = try XCTUnwrap(viewModel.currentNode)
        XCTAssertEqual(current.id, fx.b.id)
        XCTAssertTrue(current === root.findChild(withID: fx.b.id))
        XCTAssertEqual(current.allocatedSize, 2_048)
        XCTAssertEqual(viewModel.breadcrumb.map(\.id), [fx.root.id, fx.a.id, fx.b.id])
        for node in viewModel.breadcrumb {
            XCTAssertTrue(node === root.findChild(withID: node.id), "stale breadcrumb entry \(node.name)")
        }
        XCTAssertEqual(viewModel.filteredChildren.map(\.id), [fx.f2.id])

        // A retained selection survives; history leads back through rebuilt folders.
        XCTAssertTrue(viewModel.selectedNode === fx.f2)
        XCTAssertTrue(viewModel.canNavigateBack)
        viewModel.navigateBack()
        XCTAssertTrue(viewModel.currentNode === root.findChild(withID: fx.a.id))
        XCTAssertEqual(viewModel.currentNode?.allocatedSize, 5_048)

        // Dependent results are rebuilt from memory for the new tree.
        try await waitForAnalysis(viewModel)
        XCTAssertFalse(viewModel.largestFiles.contains { $0.id == fx.f1.id })
        XCTAssertTrue(viewModel.largestFiles.contains { $0.id == fx.f2.id })
        XCTAssertFalse(viewModel.isScanning)
    }

    func testCancellingLeavesTheSnapshotUnchanged() throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        viewModel.loadSnapshotForTesting(root: fx.root)
        let revision = viewModel.treeRevision

        viewModel.moveToTrash(node: fx.f1)
        viewModel.cancelMoveToTrash()
        viewModel.confirmMoveToTrash()

        XCTAssertTrue(trashedURLs.isEmpty)
        XCTAssertNil(viewModel.pendingTrashNode)
        XCTAssertTrue(viewModel.rootNode === fx.root)
        XCTAssertEqual(viewModel.treeRevision, revision)
    }

    func testRescanClearsPendingTrashAndBlocksNewRequestsUntilCancelled() throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        viewModel.loadSnapshotForTesting(root: fx.root)
        let revision = viewModel.treeRevision
        viewModel.moveToTrash(node: fx.b)
        XCTAssertTrue(viewModel.pendingTrashNode === fx.b)

        viewModel.rescan()
        XCTAssertTrue(viewModel.isScanning)
        XCTAssertNil(viewModel.pendingTrashNode)
        viewModel.confirmMoveToTrash()
        viewModel.moveToTrash(node: fx.f1)
        XCTAssertNil(viewModel.pendingTrashNode)
        viewModel.confirmMoveToTrash()
        XCTAssertTrue(trashedURLs.isEmpty)
        XCTAssertEqual(viewModel.treeRevision, revision)
        XCTAssertTrue(viewModel.rootNode === fx.root)

        viewModel.cancelScan()
        trash(fx.f1, in: viewModel)
        XCTAssertEqual(trashedURLs, [fx.f1.url])
        XCTAssertEqual(viewModel.treeRevision, revision + 1)
    }

    func testTrashCancelsSupersededAnalysis() async throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        let previous = try XCTUnwrap(viewModel.loadSnapshotForTesting(root: fx.root))
        // Stay on the main actor until the edit so cancellation precedes the first walk.
        trash(fx.f1, in: viewModel)
        do {
            try await previous.value
            XCTFail("Obsolete analysis ran to completion")
        } catch is CancellationError {}

        try await waitForAnalysis(viewModel)
        XCTAssertFalse(viewModel.largestFiles.contains { $0.id == fx.f1.id })
    }

    func testTrashFailureLeavesTheSnapshotUnchanged() throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel(failing: true)
        viewModel.loadSnapshotForTesting(root: fx.root)
        viewModel.navigateTo(node: fx.a)
        let revision = viewModel.treeRevision
        let files = viewModel.totalFiles

        trash(fx.f1, in: viewModel)

        XCTAssertTrue(viewModel.showError)
        XCTAssertTrue(viewModel.rootNode === fx.root)
        XCTAssertTrue(viewModel.currentNode === fx.a)
        XCTAssertEqual(viewModel.treeRevision, revision)
        XCTAssertEqual(viewModel.totalFiles, files)
    }

    func testProtectedTargetIsRefused() throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        viewModel.loadSnapshotForTesting(root: fx.root)
        let revision = viewModel.treeRevision

        viewModel.moveToTrash(node: fx.root)

        XCTAssertNil(viewModel.pendingTrashNode)
        XCTAssertTrue(viewModel.showError)
        XCTAssertTrue(trashedURLs.isEmpty)
        XCTAssertTrue(viewModel.rootNode === fx.root)
        XCTAssertEqual(viewModel.treeRevision, revision)
    }

    func testStaleTargetsAreRejected() throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        viewModel.loadSnapshotForTesting(root: fx.root)

        // A confirmation requested before the tree was replaced is not carried out.
        // Removing f1 rebuilds folder B, so the pending B object is no longer in the tree.
        viewModel.moveToTrash(node: fx.b)
        let replacement = fx.root.removingDescendant(withID: fx.f1.id)
        viewModel.loadSnapshotForTesting(root: replacement)
        let revision = viewModel.treeRevision
        viewModel.confirmMoveToTrash()

        XCTAssertTrue(viewModel.showError)
        XCTAssertTrue(trashedURLs.isEmpty)
        XCTAssertTrue(viewModel.rootNode === replacement)
        XCTAssertEqual(viewModel.treeRevision, revision)

        // A folder object from an older snapshot is refused even though its ID still exists.
        viewModel.showError = false
        viewModel.moveToTrash(node: fx.a)
        XCTAssertNil(viewModel.pendingTrashNode)
        XCTAssertTrue(viewModel.showError)
    }

    func testRemovingTheCurrentFolderFallsBackToItsParent() throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        viewModel.loadSnapshotForTesting(root: fx.root)
        viewModel.navigateTo(node: fx.a)
        viewModel.navigateTo(node: fx.b)
        viewModel.selectedNode = fx.f1

        trash(fx.b, in: viewModel)

        let root = try XCTUnwrap(viewModel.rootNode)
        XCTAssertEqual(viewModel.totalFiles, root.totalFileCount)
        XCTAssertEqual(viewModel.totalDirectories, root.totalDirectoryCount)
        XCTAssertEqual(viewModel.totalFiles, 3)
        XCTAssertEqual(viewModel.totalDirectories, 3)
        XCTAssertEqual(viewModel.currentNode?.id, fx.a.id)
        XCTAssertTrue(viewModel.currentNode === root.findChild(withID: fx.a.id))
        XCTAssertEqual(viewModel.breadcrumb.map(\.id), [fx.root.id, fx.a.id])
        XCTAssertNil(viewModel.selectedNode)
        XCTAssertFalse(viewModel.canNavigateForward)
        XCTAssertEqual(viewModel.filteredChildren.map(\.id), [fx.a1.id])

        viewModel.navigateBack()
        XCTAssertTrue(viewModel.currentNode === root)
        viewModel.navigateForward()
        XCTAssertEqual(viewModel.currentNode?.id, fx.a.id)
        XCTAssertFalse(viewModel.canNavigateForward)
    }

    func testActiveSearchIsRefreshed() async throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        viewModel.loadSnapshotForTesting(root: fx.root)
        try await waitForAnalysis(viewModel)
        viewModel.searchQuery = ".bin"
        try await waitUntil("initial search") { viewModel.searchResults.contains { $0.id == fx.f1.id } }

        trash(fx.f1, in: viewModel)

        XCTAssertTrue(viewModel.searchResults.isEmpty, "stale search results stay visible")
        try await waitUntil("refreshed search") { !viewModel.searchResults.isEmpty }
        XCTAssertFalse(viewModel.searchResults.contains { $0.id == fx.f1.id })
        XCTAssertTrue(viewModel.searchResults.contains { $0.id == fx.f2.id })
    }

    func testTwoRapidEditsEndWithTheLatestTree() async throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        viewModel.loadSnapshotForTesting(root: fx.root)
        try await waitForAnalysis(viewModel)
        let revision = viewModel.treeRevision

        trash(fx.f1, in: viewModel)
        XCTAssertTrue(viewModel.largestFiles.isEmpty, "stale analysis results stay visible")
        let f2 = try XCTUnwrap(viewModel.rootNode?.findChild(withID: fx.f2.id))
        trash(f2, in: viewModel)

        XCTAssertEqual(trashedURLs, [fx.f1.url, fx.f2.url])
        XCTAssertEqual(viewModel.treeRevision, revision + 2)
        let root = try XCTUnwrap(viewModel.rootNode)
        let b = try XCTUnwrap(root.findChild(withID: fx.b.id))
        XCTAssertTrue(b.children.isEmpty)
        XCTAssertEqual(b.allocatedSize, 0)

        // The analysis started for the first edit must not publish over the second.
        try await waitForAnalysis(viewModel)
        try await Task.sleep(nanoseconds: 200_000_000)
        let largest = Set(viewModel.largestFiles.map(\.id))
        XCTAssertEqual(largest, [fx.a1.id, fx.c1.id, fx.hardLink.id])
        XCTAssertFalse(viewModel.isScanning)
    }

    // MARK: - Charts

    func testEditedFolderGetsNewChartKeysAndGeometry() throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        viewModel.loadSnapshotForTesting(root: fx.root)
        let size = CGSize(width: 800, height: 600)
        let treemapBefore = TreemapLayoutKey(nodeID: fx.c.id, size: size, sizeThreshold: 0, revision: viewModel.treeRevision)
        let sunburstBefore = SunburstLayoutKey(nodeID: fx.c.id, size: size, sizeThreshold: 0, revision: viewModel.treeRevision)
        XCTAssertTrue(try TreemapLayoutEngine.layout(node: fx.c, size: size, sizeThreshold: 0)
            .contains { $0.node.id == fx.c1.id })

        // The removed hard link has no allocation, so folder C keeps its ID and its total size.
        trash(fx.hardLink, in: viewModel)
        let newC = try XCTUnwrap(viewModel.rootNode?.findChild(withID: fx.c.id))
        XCTAssertEqual(newC.allocatedSize, fx.c.allocatedSize)
        XCTAssertNil(newC.findChild(withID: fx.hardLink.id))

        let treemapAfter = TreemapLayoutKey(nodeID: newC.id, size: size, sizeThreshold: 0, revision: viewModel.treeRevision)
        let sunburstAfter = SunburstLayoutKey(nodeID: newC.id, size: size, sizeThreshold: 0, revision: viewModel.treeRevision)
        XCTAssertNotEqual(treemapBefore, treemapAfter)
        XCTAssertNotEqual(sunburstBefore, sunburstAfter)

        // A bitmap finished for the previous revision is never accepted.
        XCTAssertFalse(ChartRenderGate.accepts(rendered: treemapBefore, requested: treemapAfter, isCancelled: false))
        XCTAssertFalse(ChartRenderGate.accepts(rendered: sunburstBefore, requested: sunburstAfter, isCancelled: false))
        XCTAssertTrue(ChartRenderGate.accepts(rendered: treemapAfter, requested: treemapAfter, isCancelled: false))
        XCTAssertFalse(ChartRenderGate.accepts(rendered: treemapAfter, requested: treemapAfter, isCancelled: true))
    }

    func testNewChartGeometryExcludesTheRemovedItem() throws {
        let fx = try makeFixture()
        let viewModel = makeViewModel()
        viewModel.loadSnapshotForTesting(root: fx.root)
        let size = CGSize(width: 800, height: 600)
        XCTAssertTrue(try TreemapLayoutEngine.layout(node: fx.root, size: size, sizeThreshold: 0)
            .contains { $0.node.id == fx.f1.id })
        XCTAssertTrue(try SunburstLayoutEngine.layout(node: fx.root, sizeThreshold: 0)
            .contains { $0.node.id == fx.f1.id })

        trash(fx.f1, in: viewModel)
        let root = try XCTUnwrap(viewModel.rootNode)

        let rects = try TreemapLayoutEngine.layout(node: root, size: size, sizeThreshold: 0)
        let slices = try SunburstLayoutEngine.layout(node: root, sizeThreshold: 0)
        XCTAssertFalse(rects.contains { $0.node.id == fx.f1.id })
        XCTAssertFalse(slices.contains { $0.node.id == fx.f1.id })
        XCTAssertTrue(rects.contains { $0.node.id == fx.f2.id })
        XCTAssertTrue(slices.contains { $0.node.id == fx.f2.id })

        // A folder that shrinks below the size threshold drops out of the new geometry.
        let threshold: Int64 = 6_000
        XCTAssertTrue(try TreemapLayoutEngine.layout(node: fx.root, size: size, sizeThreshold: threshold)
            .contains { $0.node.id == fx.a.id })
        XCTAssertFalse(rects.isEmpty)
        XCTAssertFalse(try TreemapLayoutEngine.layout(node: root, size: size, sizeThreshold: threshold)
            .contains { $0.node.id == fx.a.id })
    }
}
