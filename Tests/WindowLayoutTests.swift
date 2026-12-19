import SwiftUI
import XCTest
@testable import DiskInventoryZed

final class WindowLayoutTests: XCTestCase {
    @MainActor
    func testSplitViewFitsWithSearchAndCleanupActive() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let saved = ["lastScanPath", "defaultViewMode"].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(repeating: 1, count: 8192).write(to: folder.appendingPathComponent("product.swift"))

        // A toolbar in isolation can fit while the split view's minimum pushes
        // the outline and inspector offscreen. Measure the complete window.
        let model = AppViewModel()
        let host = NSHostingView(rootView: ContentView()
            .environmentObject(model)
            .frame(minWidth: 900, minHeight: 600))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        @MainActor func checkBounds(_ state: String) async throws {
            for size in [CGSize(width: 900, height: 600), CGSize(width: 1200, height: 800),
                         CGSize(width: 1510, height: 967)] {
                window.setContentSize(size)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 50_000_000)
                host.layoutSubtreeIfNeeded()
                let minimum = host.fittingSize
                XCTAssertLessThanOrEqual(minimum.width, size.width, state)
                XCTAssertLessThanOrEqual(minimum.height, size.height, state)
                XCTAssertEqual(host.bounds.size, size, state)
                if let tabs = analysisTabs(in: host) {
                    let frame = tabs.convert(tabs.bounds, to: host)
                    XCTAssertTrue(host.bounds.contains(frame), "Analysis tabs clipped in \(state) at \(size)")
                }
            }
        }

        try await checkBounds("Startup")
        model.viewMode = .treemap
        model.scan(url: folder)
        for _ in 0..<500 where model.isScanning { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(model.rootNode)
        try await checkBounds("Types")
        model.searchQuery = "product"
        try await checkBounds("Search")

        let tabs = try XCTUnwrap(analysisTabs(in: host))
        tabs.selectedSegment = try XCTUnwrap((0..<tabs.segmentCount).first { tabs.label(forSegment: $0) == "Cleanup" })
        tabs.sendAction(tabs.action, to: tabs.target)
        try await checkBounds("Cleanup")
        XCTAssertEqual(model.colorPalette, .cleanupGuidance)
        model.viewMode = .list
        try await checkBounds("List")
        model.viewMode = .sunburst
        model.searchQuery = ""
        try await checkBounds("Sunburst")
    }

    @MainActor
    private func analysisTabs(in view: NSView) -> NSSegmentedControl? {
        if let tabs = view as? NSSegmentedControl,
           (0..<tabs.segmentCount).contains(where: { tabs.label(forSegment: $0) == "Cleanup" }) {
            return tabs
        }
        for child in view.subviews {
            if let tabs = analysisTabs(in: child) { return tabs }
        }
        return nil
    }
}
