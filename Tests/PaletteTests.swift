import SwiftUI
import XCTest
@testable import DiskInventoryZed

final class PaletteTests: XCTestCase {
    func testLegendSymbolsAndContrast() throws {
        let categories = CleanupCategory.allCases
        XCTAssertEqual(Set(categories.map(\.symbol)).count, 5)
        XCTAssertEqual(Set(categories.map(\.label)).count, 5)
        XCTAssertEqual(Set(categories.map(\.color)).count, 5)
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        for category in categories {
            let rgb = try XCTUnwrap(NSColor(category.color).usingColorSpace(.sRGB))
            let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
                + 0.0722 * linear(rgb.blueComponent)
            XCTAssertGreaterThanOrEqual((luminance + 0.05) / 0.05, 4.5, category.label)
            // Representative light and dark chrome behind the symbols.
            XCTAssertGreaterThanOrEqual((linear(235 / 255) + 0.05) / (luminance + 0.05), 3.0, category.label)
            XCTAssertGreaterThanOrEqual((luminance + 0.05) / (linear(40 / 255) + 0.05), 3.0, category.label)
        }
    }

    @MainActor
    func testSwitchPreservesScanSearchClassificationAndTrashProtection() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let build = folder.appendingPathComponent(".build")
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data(repeating: 1, count: 8192)
        try data.write(to: folder.appendingPathComponent("Package.swift"))
        try data.write(to: build.appendingPathComponent("product.swift"))

        let defaults = UserDefaults.standard
        let keys = ["lastScanPath", "showHiddenFiles", "skipDeveloperFolders", "sizeThreshold"]
        let saved = keys.map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        let model = AppViewModel()
        XCTAssertEqual(model.colorPalette, .fileType)
        model.showHiddenFiles = true
        model.skipDeveloperFolders = false
        model.sizeThreshold = 1
        model.scan(url: folder)
        try await waitFor { !model.isScanning && !model.isAnalyzing }
        let root = try XCTUnwrap(model.rootNode)
        let direct = try XCTUnwrap(root.children.first { $0.name == ".build" })
        let unknown = try XCTUnwrap(root.children.first { $0.name == "Package.swift" })
        let file = try XCTUnwrap(direct.children.first)
        model.navigateTo(node: direct)
        model.navigateTo(node: file)
        model.selectedExtension = "swift"
        model.searchQuery = "product.swift"
        try await waitFor { !model.searchResults.isEmpty }
        let items = [direct, file, unknown]
        let metadata = items.map { model.cleanupMetadata(for: $0) }
        XCTAssertEqual(metadata.map { $0?.category }, [.regenerable, .regenerable, .unknown])
        XCTAssertEqual(metadata[1]?.inheritedFrom, ".build")
        let order = model.sortOrder
        model.selectedCategory = .regenerable
        for palette in [ColorPalette.cleanupGuidance, .fileType, .cleanupGuidance] {
            model.colorPalette = palette
            XCTAssertEqual(items.map { model.cleanupMetadata(for: $0) }, metadata)
            XCTAssertTrue(model.rootNode === root && model.currentNode === direct && model.selectedNode === file)
            XCTAssertEqual(model.filteredChildren, [file])
            XCTAssertEqual(model.searchQuery, "product.swift")
            XCTAssertEqual(model.selectedExtension, "swift")
            XCTAssertEqual(model.sortOrder, order)
            XCTAssertEqual(model.totalFiles, root.totalFileCount)
            XCTAssertEqual(model.totalDirectories, root.totalDirectoryCount)
            XCTAssertEqual(model.selectedCategory, .regenerable)
            let cursor = model.chartCursor(for: direct)
            if palette == .fileType {
                XCTAssertNil(cursor)
            } else {
                XCTAssertEqual(cursor?.category, .regenerable)
            }
            let expected = palette == .fileType ? FileTypeColors.color(for: file) : CleanupCategory.regenerable.color
            XCTAssertEqual(palette.color(for: file, category: cursor?.category), expected)
            model.moveToTrash(node: root)
            XCTAssertNil(model.pendingTrashNode)
            XCTAssertTrue(model.showError)
            model.showError = false
        }

        // Trash rebuilds ancestors, but the sibling and its child keep their identity.
        let updated = root.removingDescendant(withID: unknown.id)
        let resolver = CleanupResolver(root: updated)
        XCTAssertTrue(updated.children.first === direct)
        XCTAssertEqual(resolver.metadata(for: file)?.category, .unknown)

        let unavailable = AppViewModel(catalog: nil)
        unavailable.scan(url: folder)
        try await waitFor { !unavailable.isScanning && !unavailable.isAnalyzing }
        let item = try XCTUnwrap(unavailable.rootNode?.children.first)
        for palette in ColorPalette.allCases {
            unavailable.colorPalette = palette
            XCTAssertEqual(unavailable.colorPalette, .fileType)
            XCTAssertNil(unavailable.cleanupMetadata(for: item))
            XCTAssertEqual(palette.color(for: item, category: nil), FileTypeColors.color(for: item))
        }
        XCTAssertEqual(AppViewModel().colorPalette, .fileType)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for the fixture scan or search.")
    }
}
