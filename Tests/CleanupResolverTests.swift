import Foundation
import XCTest
@testable import DiskInventoryZed

final class CleanupResolverTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/Fixture", isDirectory: true)
    private let xcode = "Library/Developer/Xcode"

    private func node(
        _ path: String, _ kind: FileNode.Kind = .directory,
        package: Bool? = nil, link: Bool? = nil, unreadable: Bool = false,
        children: [FileNode] = []
    ) -> FileNode {
        let url = home.appendingPathComponent(path, isDirectory: kind == .directory)
        return FileNode(
            id: url.path, url: url, name: url.lastPathComponent, kind: kind,
            isPackage: package, isSymbolicLink: link,
            extension: url.pathExtension.isEmpty ? nil : url.pathExtension,
            logicalSize: 1, allocatedSize: 1, children: children,
            errorDescription: unreadable ? "Unreadable" : nil
        )
    }

    private func resolver(_ root: FileNode) -> CleanupResolver {
        CleanupResolver(root: root, home: home)
    }

    func testBundledCatalogFixtures() throws {
        let catalog = try XCTUnwrap(CleanupCatalog.bundled)
        XCTAssertEqual(catalog.version, 2)
        let cases: [(FileNode, CleanupCategory, String?)] = [
            (node(xcode + "/DerivedData"), .regenerable, "xcode.derived-data"),
            (node(xcode + "/DerivedData-old"), .unknown, nil),
            (node("Documents/DerivedData"), .unknown, nil),
            (node(xcode + "/DerivedData", .file), .unknown, nil),
            (node(xcode + "/DerivedData", .symbolicLink), .unknown, nil),
            (node(xcode + "/Archives"), .preserve, "xcode.archives"),
            (node(xcode + "/OldArchives"), .unknown, nil),
            (node("Work/.git"), .preserve, "git.metadata"),
            (node("Work/.git-copy"), .unknown, nil),
            (node("Work/.git", .file), .unknown, nil),
            (node("Work/.build"), .unknown, nil),
            (node("Downloads/Installer.DMG", .file), .review, "downloads.disk-image"),
            (node("Downloads/Installer.dmg.zip", .file), .review, "downloads.zip-archive"),
    (node("Downloads/Installer.dmg.txt", .file), .unknown, nil),
            (node("Downloads/Installer.dmg", .file, unreadable: true), .unknown, nil),
            (node("Downloads/Installer.dmg", .directory), .unknown, nil),
            (node("Documents/Installer.dmg", .file), .unknown, nil),
            (node("Downloads-old/Installer.dmg", .file), .unknown, nil),
            (node("Pictures/Family.photoslibrary", .package), .manageThroughApp, "photos.library"),
            (node("Pictures/Family.photoslibrary", package: true), .manageThroughApp, "photos.library"),
            (node("Pictures/Family.photoslibrary"), .unknown, nil),
            (node("Pictures/Family", children: [node("Pictures/Family/IMG.JPG", .file)]), .unknown, nil),
            (node("Pictures/Other.app", .package), .unknown, nil),
            (node("Pictures/Photo.jpg", .file), .unknown, nil),
            (node("Library/Caches"), .regenerable, "user.caches"),
            (node("Documents/Library/Caches"), .unknown, nil),
            (node(xcode + "/iOS DeviceSupport"), .regenerable, "xcode.device-support"),
            (node(xcode + "/iOS DeviceSupport", .file), .unknown, nil),
            (node("Library/Developer/CoreSimulator/Caches"), .regenerable, "simulator.caches"),
            (node("Library/Developer/CoreSimulator/Caches", link: true), .unknown, nil),
            (node(".npm/_cacache"), .regenerable, "npm.cache"),
            (node(".npm/_logs"), .unknown, nil),
            (node(".gradle/caches"), .regenerable, "gradle.caches"),
            (node("Work/.gradle/caches"), .unknown, nil),
            (node("Downloads/Setup.PKG", .file), .review, "downloads.installer-package"),
            (node("Desktop/Setup.pkg", .file), .unknown, nil),
            (node("Downloads/Photos.zip", .file), .review, "downloads.zip-archive"),
            (node("Downloads/Old/Photos.zip", .file), .unknown, nil),
            (node(".Trash"), .manageThroughApp, "finder.trash"),
            (node("Work/.Trash"), .unknown, nil),
            (node("Library/Developer/CoreSimulator/Devices"), .manageThroughApp, "simulator.devices"),
            (node("Library/Developer/CoreSimulator/Devices-old"), .unknown, nil),
            (node("Library/Application Support/MobileSync/Backup"), .manageThroughApp, "ios.backups"),
            (node("Library/Application Support/MobileSync"), .unknown, nil),
            (node("Library/Mail"), .manageThroughApp, "mail.data"),
            (node("Library/Mail", .file), .unknown, nil),
            (node("Library/Messages"), .manageThroughApp, "messages.data"),
            (node("Documents/Messages"), .unknown, nil),
            (node("Library/Mobile Documents"), .manageThroughApp, "icloud.drive"),
            (node("Library/Mobile Documents", link: true), .unknown, nil),
            (node("Music/Music Library.musiclibrary", .package), .manageThroughApp, "music.library"),
            (node("Music/Music Library.musiclibrary"), .unknown, nil),
            (node("Work/.hg"), .preserve, "hg.metadata"),
            (node("Work/.hg", .file), .unknown, nil),
            (node("Work/.svn"), .preserve, "svn.metadata"),
            (node("Work/.svn-old"), .unknown, nil),
            (node("Library/Keychains"), .preserve, "user.keychains"),
            (node("Documents/Keychains"), .unknown, nil)
        ]
        for (root, category, ruleID) in cases {
            let metadata = try XCTUnwrap(resolver(root).metadata(for: root))
            XCTAssertEqual(metadata.category, category, root.name)
            XCTAssertEqual(metadata.ruleID, ruleID, root.name)
            XCTAssertFalse(metadata.inherited)
            XCTAssertFalse(metadata.reason.isEmpty)
            XCTAssertFalse(metadata.consequence.isEmpty)
        }
    }

    func testSubtreesCarryTheFirstRuleDownActualEdgesOnly() throws {
        let derived = xcode + "/DerivedData"
        let children = [
            node(derived + "/nested/.git"),
            node(derived + "/nested/binary", .file),
            node(derived + "/nested/unreadable", .file, unreadable: true),
            node(derived + "/nested/link", .symbolicLink),
            node(derived + "/nested/Family.photoslibrary", .package)
        ]
        let nested = node(derived + "/nested", children: children)
        let folder = node(derived, children: [nested])
        let archives = node(xcode + "/Archives")
        let sibling = node(derived + "-old")
        let parent = node(xcode, children: [folder, archives, sibling])
        XCTAssertEqual(resolver(parent).metadata(for: archives)?.category, .preserve)
        XCTAssertEqual(resolver(parent).metadata(for: sibling)?.category, .unknown)
        let onlyGreenChild = node(xcode, children: [folder])
        XCTAssertEqual(resolver(onlyGreenChild).metadata(for: onlyGreenChild)?.category, .unknown)

        for root in [folder, parent] {
            let scan = resolver(root)
            let direct = try XCTUnwrap(scan.metadata(for: folder))
            XCTAssertFalse(direct.inherited)
            let zoom = try XCTUnwrap(scan.cursor(for: nested))
            XCTAssertEqual(zoom.metadata.inheritedFrom, "DerivedData")
            for child in children {
                let metadata = zoom.child(child).metadata
                XCTAssertEqual(scan.metadata(for: child), metadata)
                XCTAssertEqual(metadata.category, .regenerable)
                XCTAssertEqual(metadata.ruleID, direct.ruleID)
                XCTAssertEqual(metadata.inheritedFrom, "DerivedData")
                XCTAssertEqual(metadata.reason, direct.reason)
                XCTAssertEqual(metadata.consequence, direct.consequence)
            }
        }
    }

    func testSiblingMarkerRequiresScannedFileAndRefreshesWithTreeRevision() throws {
        let leaf = node("Project/.build/file", .file)
        let build = node("Project/.build", children: [leaf])
        let path = "Project/Package.swift"
        let marker = node(path, .file)
        let project = node("Project", children: [build, marker])
        let before = resolver(project)
        XCTAssertEqual(before.metadata(for: build)?.ruleID, "swiftpm.build")
        XCTAssertEqual(before.metadata(for: leaf)?.inheritedFrom, ".build")
        let after = project.removingDescendant(withID: marker.id)
        XCTAssertTrue(after.children.first === build)
        XCTAssertEqual(resolver(after).metadata(for: leaf)?.category, .unknown)
        XCTAssertEqual(before.metadata(for: leaf)?.category, .regenerable)
        XCTAssertNil(resolver(after).metadata(for: marker))
        XCTAssertNil(resolver(after).metadata(for: node("Project/.build")))
        XCTAssertEqual(resolver(build).metadata(for: leaf)?.category, .unknown)
        for skippedOrInvalid in [[], [node(path)], [node(path, .symbolicLink)],
                                 [node(path, .file, link: true)], [node(path, .file, unreadable: true)]] {
            let root = node("Project", children: [build] + skippedOrInvalid)
            XCTAssertEqual(resolver(root).metadata(for: build)?.category, .unknown)
        }
        let linked = node("Project", link: true, children: [build, marker])
        XCTAssertEqual(resolver(linked).metadata(for: leaf)?.category, .unknown)
    }

    func testManifestSiblingRules() throws {
        for (folder, manifest, ruleID) in [("node_modules", "package.json", "node.modules"),
                                           ("Pods", "Podfile", "cocoapods.pods"),
                                           ("target", "Cargo.toml", "cargo.target")] {
            let leaf = node("Web/\(folder)/left-pad/index.js", .file)
            let inner = node("Web/\(folder)/left-pad", children: [leaf])
            let dir = node("Web/\(folder)", children: [inner])
            let marker = node("Web/\(manifest)", .file)
            let with = resolver(node("Web", children: [dir, marker]))
            let match = try XCTUnwrap(with.metadata(for: dir))
            XCTAssertEqual(match.category, .regenerable, folder)
            XCTAssertEqual(match.ruleID, ruleID, folder)
            let inherited = try XCTUnwrap(with.metadata(for: leaf))
            XCTAssertEqual(inherited.category, .regenerable, folder)
            XCTAssertTrue(inherited.inherited, folder)
            let without = resolver(node("Web", children: [dir]))
            XCTAssertEqual(without.metadata(for: dir)?.category, .unknown, folder)
        }
    }

    func testPreservedProjectAndUnavailableCatalog() throws {
        let build = node("Work/.git/Project/.build")
        let project = node("Work/.git/Project", children: [build, node("Work/.git/Project/Package.swift", .file)])
        let root = node("Work/.git", children: [project])
        let scan = resolver(root)
        let match = try XCTUnwrap(scan.metadata(for: build))
        XCTAssertEqual(match.category, .preserve)
        XCTAssertEqual(match.inheritedFrom, ".git")
        XCTAssertEqual(scan.catalogVersion, 2)
        let unavailable = CleanupResolver(root: root, catalog: nil, home: home)
        XCTAssertNil(unavailable.catalogVersion)
        XCTAssertNil(unavailable.metadata(for: root))
        XCTAssertNil(unavailable.metadata(for: build))
        XCTAssertEqual(root.findChild(withID: build.id), build)
    }

    private func rule(_ id: String, _ category: String, priority: Int = 1) -> [String: Any] {
        ["id": id, "category": category, "priority": priority, "kind": "directory",
         "scope": "subtree", "match": ["homePath": ["Downloads"]],
         "reason": "Matched", "consequence": "Check first."]
    }

    private func catalog(_ rules: [[String: Any]], version: Int = 1) throws -> CleanupCatalog {
        let data = try JSONSerialization.data(withJSONObject: ["version": version, "rules": rules])
        return try CleanupCatalog(data: data)
    }

    func testPriorityThenCategoryThenIDBeforePropagatingAndItemScope() throws {
        let image = node("Downloads/image.dmg", .file)
        let root = node("Downloads", children: [image])
        var imageRule = rule("file", "preserve", priority: 999)
        imageRule["kind"] = "file"
        imageRule["scope"] = "item"
        imageRule["match"] = ["homeDirectory": ["Downloads"], "extension": "dmg"] as [String: Any]
        var rules = [rule("green", "regenerable"), rule("review", "review"),
                     rule("app", "manage_through_app"), rule("z", "preserve"),
                     rule("a", "preserve"), rule("higher", "regenerable", priority: 2)]
        for expected in ["higher", "a", "z", "app", "review", "green"] {
            let scan = CleanupResolver(root: root, catalog: try catalog(rules + [imageRule]), home: home)
            XCTAssertEqual(scan.metadata(for: root)?.ruleID, expected)
            XCTAssertEqual(scan.metadata(for: image)?.ruleID, expected)
            rules.removeLast()
        }
        var item = rule("item", "review")
        item["scope"] = "item"
        let scan = CleanupResolver(root: root, catalog: try catalog([item, imageRule]), home: home)
        XCTAssertEqual(scan.metadata(for: root)?.ruleID, "item")
        XCTAssertEqual(scan.metadata(for: image)?.ruleID, "file")
        XCTAssertEqual(scan.metadata(for: image)?.inherited, false)
    }

    func testInvalidCatalogRejectsEntireDocument() {
        let valid = rule("one", "regenerable")
        XCTAssertThrowsError(try catalog([]))
        XCTAssertThrowsError(try catalog([valid], version: 0))
        XCTAssertThrowsError(try catalog([valid, valid]))
        XCTAssertThrowsError(try CleanupCatalog(data: Data("broken".utf8)))
        let invalid: [(String, Any)] = [
            ("category", "unknown"), ("category", "retire"), ("scope", "item"), ("scope", "other"),
            ("kind", "link"), ("kind", "file"), ("priority", "1"), ("reason", " "),
            ("consequence", ""), ("id", ""), ("match", ["homePath": [String]()]),
            ("match", ["homePath": [".."]]), ("match", ["homePath": ["a/b"]]),
            ("match", ["name": ".build", "siblingFil": "Package.swift"]),
            ("match", ["name": ".build", "siblingFile": "a/b"]),
            ("match", ["extension": ".dmg"]), ("match", ["script": "example"])
        ]
        for (key, value) in invalid {
            var second = rule("two", "regenerable")
            second[key] = value
            XCTAssertThrowsError(try catalog([valid, second]), key)
        }
    }

    func testDeepInheritanceIsIterative() throws {
        let depth = 1_500
        let base = xcode + "/DerivedData"
        let leaf = node(base + String(repeating: "/d", count: depth) + "/file", .file)
        var root = leaf
        for level in (0...depth).reversed() {
            root = node(base + String(repeating: "/d", count: level), children: [root])
        }
        let scan = resolver(root)
        var cursor = try XCTUnwrap(scan.cursor(for: root))
        while let child = cursor.node.children.first { cursor = cursor.child(child) }
        XCTAssertEqual(cursor.metadata.inheritedFrom, "DerivedData")
        XCTAssertEqual(scan.metadata(for: leaf), cursor.metadata)
    }
}
