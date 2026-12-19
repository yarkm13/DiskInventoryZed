import Foundation
import XCTest
@testable import DiskInventoryZed

final class FileNodeTests: XCTestCase {
    func testPathLookupAndRemovalKeepSnapshotsImmutable() {
        let file = FileNode(
            url: URL(fileURLWithPath: "/tmp/root/folder/file.bin"),
            name: "file.bin",
            kind: .file,
            logicalSize: 10,
            allocatedSize: 16
        )
        let folder = FileNode(
            url: URL(fileURLWithPath: "/tmp/root/folder"),
            name: "folder",
            kind: .directory,
            logicalSize: 10,
            allocatedSize: 16,
            children: [file]
        )
        let root = FileNode(
            url: URL(fileURLWithPath: "/tmp/root"),
            name: "root",
            kind: .directory,
            logicalSize: 10,
            allocatedSize: 16,
            children: [folder]
        )

        XCTAssertEqual(root.path(to: file.id)?.map(\.displayName), ["root", "folder", "file.bin"])

        let updated = root.removingDescendant(withID: file.id)
        XCTAssertEqual(root.allocatedSize, 16)
        XCTAssertEqual(root.children.first?.children.count, 1)
        XCTAssertEqual(updated.allocatedSize, 0)
        XCTAssertEqual(updated.children.first?.children.count, 0)
    }

    func testDirectoryChildrenOnlyReturnsNavigableDirectories() {
        let file = FileNode(
            url: URL(fileURLWithPath: "/tmp/file"),
            name: "file",
            kind: .file,
            logicalSize: 1,
            allocatedSize: 1
        )
        let directory = FileNode(
            url: URL(fileURLWithPath: "/tmp/folder"),
            name: "folder",
            kind: .directory,
            logicalSize: 0,
            allocatedSize: 0
        )
        let root = FileNode(
            url: URL(fileURLWithPath: "/tmp"),
            name: "tmp",
            kind: .directory,
            logicalSize: 1,
            allocatedSize: 1,
            children: [file, directory]
        )

        XCTAssertEqual(root.directoryChildren?.map(\.id), [directory.id])
    }

    func testVeryDeepTreesCanBeSearchedAndUpdatedWithoutRecursion() {
        let depth = 5_000
        var node = FileNode(
            url: URL(fileURLWithPath: "/tmp/deep/leaf.bin"),
            name: "leaf.bin",
            kind: .file,
            logicalSize: 1,
            allocatedSize: 4_096
        )
        let leafID = node.id

        for index in (0..<depth).reversed() {
            node = FileNode(
                id: "/tmp/deep/\(index)",
                url: URL(fileURLWithPath: "/tmp/deep/\(index)"),
                name: String(index),
                kind: .directory,
                logicalSize: node.logicalSize,
                allocatedSize: node.allocatedSize,
                children: [node]
            )
        }

        XCTAssertEqual(node.path(to: leafID)?.count, depth + 1)
        XCTAssertNotNil(node.findChild(withID: leafID))

        let updated = node.removingDescendant(withID: leafID)
        XCTAssertNil(updated.findChild(withID: leafID))
        XCTAssertEqual(updated.allocatedSize, 0)
    }

    func testHiddenPackageCountsSurviveImmutableTreeUpdates() {
        let package = FileNode(
            url: URL(fileURLWithPath: "/tmp/App.app"),
            name: "App.app",
            kind: .package,
            isPackage: true,
            logicalSize: 1_000,
            allocatedSize: 2_000,
            totalFileCount: 12,
            totalDirectoryCount: 4
        )
        let root = FileNode(
            url: URL(fileURLWithPath: "/tmp"),
            name: "tmp",
            kind: .directory,
            logicalSize: package.logicalSize,
            allocatedSize: package.allocatedSize,
            children: [package]
        )

        XCTAssertEqual(root.descendantCounts().files, 12)
        XCTAssertEqual(root.descendantCounts().directories, 5)

        let updated = root.removingDescendant(withID: package.id)
        XCTAssertEqual(updated.descendantCounts().files, 0)
        XCTAssertEqual(updated.descendantCounts().directories, 1)
    }

    // MARK: - Tree edits

    private func file(
        _ path: String,
        logical: Int64,
        allocated: Int64,
        hardLinkDuplicate: Bool = false
    ) -> FileNode {
        FileNode(
            url: URL(fileURLWithPath: path),
            name: (path as NSString).lastPathComponent,
            kind: .file,
            logicalSize: logical,
            allocatedSize: allocated,
            isHardLinkDuplicate: hardLinkDuplicate
        )
    }

    /// Builds a container the way the scanner does: children in scanner order, sums from children.
    private func folder(_ path: String, kind: FileNode.Kind = .directory, _ children: [FileNode]) -> FileNode {
        let sorted = children.sorted(by: FileNode.scannerOrder)
        return FileNode(
            url: URL(fileURLWithPath: path),
            name: (path as NSString).lastPathComponent,
            kind: kind,
            isPackage: kind == .package,
            logicalSize: sorted.reduce(0) { $0 + $1.logicalSize },
            allocatedSize: sorted.reduce(0) { $0 + $1.allocatedSize },
            children: sorted,
            totalFileCount: sorted.reduce(0) { $0 + $1.totalFileCount },
            totalDirectoryCount: 1 + sorted.reduce(0) { $0 + $1.totalDirectoryCount }
        )
    }

    private func assertAggregates(
        _ node: FileNode,
        logical: Int64,
        allocated: Int64,
        files: Int,
        directories: Int,
        _ label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(node.logicalSize, logical, "\(label) logical", file: file, line: line)
        XCTAssertEqual(node.allocatedSize, allocated, "\(label) allocated", file: file, line: line)
        XCTAssertEqual(node.totalFileCount, files, "\(label) files", file: file, line: line)
        XCTAssertEqual(node.totalDirectoryCount, directories, "\(label) directories", file: file, line: line)
    }

    private struct EditFixture {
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

    private func makeEditFixture() -> EditFixture {
        let f1 = file("/r/A/B/f1.bin", logical: 100, allocated: 4_096)
        let f2 = file("/r/A/B/f2.bin", logical: 50, allocated: 2_048)
        let b = folder("/r/A/B", [f1, f2])
        let a1 = file("/r/A/a1.bin", logical: 30, allocated: 3_000)
        let a = folder("/r/A", [b, a1])
        let c1 = file("/r/C/c1.bin", logical: 500, allocated: 8_192)
        let hardLink = file("/r/C/link.bin", logical: 500, allocated: 0, hardLinkDuplicate: true)
        let c = folder("/r/C", [c1, hardLink])
        let root = folder("/r", [a, c])
        return EditFixture(root: root, a: a, b: b, c: c, f1: f1, f2: f2, a1: a1, c1: c1, hardLink: hardLink)
    }

    func testRebuiltFoldersKeepTheirIDsButCompareUnequalEvenWhenSizeIsUnchanged() throws {
        let fx = makeEditFixture()
        let updated = fx.root.removingDescendant(withID: fx.hardLink.id)
        let newC = try XCTUnwrap(updated.findChild(withID: fx.c.id))

        XCTAssertEqual(updated.id, fx.root.id)
        XCTAssertNotEqual(updated, fx.root)
        XCTAssertEqual(newC.id, fx.c.id)
        XCTAssertEqual(newC.allocatedSize, fx.c.allocatedSize)
        XCTAssertNotEqual(newC, fx.c)
        XCTAssertEqual(Set([newC, fx.c]).count, 2)
        XCTAssertEqual(updated.findChild(withID: fx.a.id), fx.a)
    }

    func testRemovingFileUpdatesEveryAncestorAndRepositionsShrunkChild() {
        let fx = makeEditFixture()
        assertAggregates(fx.b, logical: 150, allocated: 6_144, files: 2, directories: 1, "B before")
        assertAggregates(fx.a, logical: 180, allocated: 9_144, files: 3, directories: 2, "A before")
        assertAggregates(fx.root, logical: 1_180, allocated: 17_336, files: 5, directories: 4, "root before")
        XCTAssertEqual(fx.root.children.map(\.id), [fx.a.id, fx.c.id])

        let updated = fx.root.removingDescendant(withID: fx.f1.id)

        let newA = updated.findChild(withID: fx.a.id)!
        let newB = updated.findChild(withID: fx.b.id)!
        assertAggregates(newB, logical: 50, allocated: 2_048, files: 1, directories: 1, "B")
        assertAggregates(newA, logical: 80, allocated: 5_048, files: 2, directories: 2, "A")
        assertAggregates(updated, logical: 1_080, allocated: 13_240, files: 4, directories: 4, "root")

        // B shrank below its sibling a1.bin, and A below C, so both are repositioned.
        XCTAssertEqual(newA.children.map(\.id), [fx.a1.id, fx.b.id])
        XCTAssertEqual(updated.children.map(\.id), [fx.c.id, fx.a.id])

        // Unrelated nodes are shared, not copied.
        XCTAssertTrue(updated.children.first === fx.c)
        XCTAssertTrue(newA.children.first === fx.a1)
        XCTAssertTrue(newB.children.first === fx.f2)
        XCTAssertTrue(fx.c.children.contains { $0 === fx.hardLink })
        XCTAssertEqual(updated.findChild(withID: fx.hardLink.id)?.allocatedSize, 0)
        XCTAssertEqual(updated.findChild(withID: fx.hardLink.id)?.isHardLinkDuplicate, true)

        // The original snapshot is untouched.
        assertAggregates(fx.root, logical: 1_180, allocated: 17_336, files: 5, directories: 4, "original root")
        assertAggregates(fx.a, logical: 180, allocated: 9_144, files: 3, directories: 2, "original A")
        XCTAssertEqual(fx.root.children.map(\.id), [fx.a.id, fx.c.id])
        XCTAssertNotNil(fx.root.findChild(withID: fx.f1.id))
    }

    func testRemovingDirectoryAfterFileUpdatesEveryLevel() {
        let fx = makeEditFixture()
        let afterFile = fx.root.removingDescendant(withID: fx.f1.id)
        let afterDirectory = afterFile.removingDescendant(withID: fx.b.id)

        let newA = afterDirectory.findChild(withID: fx.a.id)!
        assertAggregates(newA, logical: 30, allocated: 3_000, files: 1, directories: 1, "A")
        assertAggregates(afterDirectory, logical: 1_030, allocated: 11_192, files: 3, directories: 3, "root")
        XCTAssertEqual(afterDirectory.children.map(\.id), [fx.c.id, fx.a.id])
        XCTAssertNil(afterDirectory.findChild(withID: fx.b.id))
        XCTAssertNil(afterDirectory.findChild(withID: fx.f2.id))
        XCTAssertTrue(afterDirectory.children.first === fx.c)

        // Earlier snapshots keep their own values.
        assertAggregates(afterFile, logical: 1_080, allocated: 13_240, files: 4, directories: 4, "intermediate root")
        XCTAssertNotNil(afterFile.findChild(withID: fx.b.id))
    }

    func testRemovingLastChildLeavesEmptyFolder() {
        let fx = makeEditFixture()
        let afterFirst = fx.root.removingDescendant(withID: fx.f1.id)
        let afterLast = afterFirst.removingDescendant(withID: fx.f2.id)

        let newB = afterLast.findChild(withID: fx.b.id)!
        XCTAssertTrue(newB.children.isEmpty)
        assertAggregates(newB, logical: 0, allocated: 0, files: 0, directories: 1, "empty B")
        let newA = afterLast.findChild(withID: fx.a.id)!
        assertAggregates(newA, logical: 30, allocated: 3_000, files: 1, directories: 2, "A")
        assertAggregates(afterLast, logical: 1_030, allocated: 11_192, files: 3, directories: 4, "root")
    }

    func testRemovingFromExpandedPackageUpdatesPackageSizes() {
        let inner = file("/r/App.app/Contents/inner.bin", logical: 100, allocated: 4_096)
        let other = file("/r/App.app/Contents/other.bin", logical: 10, allocated: 512)
        let package = folder("/r/App.app", kind: .package, [inner, other])
        let sibling = file("/r/z.bin", logical: 1, allocated: 100)
        let root = folder("/r", [package, sibling])
        assertAggregates(package, logical: 110, allocated: 4_608, files: 2, directories: 1, "package before")

        let updated = root.removingDescendant(withID: inner.id)

        let newPackage = updated.findChild(withID: package.id)!
        XCTAssertEqual(newPackage.kind, .package)
        XCTAssertTrue(newPackage.isPackage)
        assertAggregates(newPackage, logical: 10, allocated: 512, files: 1, directories: 1, "package")
        assertAggregates(updated, logical: 11, allocated: 612, files: 2, directories: 2, "root")
        XCTAssertTrue(updated.children.contains { $0 === sibling })
        XCTAssertEqual(updated.children.map(\.id), [package.id, sibling.id])
    }
}
