// Disk Inventory Zed — a modern, fast, native disk usage visualizer
// https://github.com/yourusername/DiskInventoryZed
//
// Copyright (C) 2026 Matt Ivan
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.
//
// Design inspiration: Disk Inventory X by Tjark Derlien, KDirStat by Alexander Lehmann

import SwiftUI

/// Inputs that change the geometry of the treemap.
struct TreemapLayoutKey: Equatable, Sendable {
    let nodeID: String
    let size: CGSize
    let sizeThreshold: Int64
    /// Identifies the committed tree, so an edited folder with the same ID never reuses old geometry.
    let revision: Int
    var palette: ColorPalette = .fileType
}

/// Everything that changes what the treemap looks like.
private struct TreemapRenderKey: Equatable {
    let layout: TreemapLayoutKey
    let scale: CGFloat
    let highlight: ChartHighlight
    let isStopped: Bool
    let drawRequest: Int
}

private struct TreemapRendering {
    let layout: TreemapLayoutKey
    let highlight: ChartHighlight
    let rects: [TreemapRect]
    let image: RenderedChartImage
}

struct TreemapView: View {
    let node: FileNode
    let revision: Int
    @EnvironmentObject var viewModel: AppViewModel
    @Environment(\.displayScale) private var displayScale
    @State private var hoveredRect: TreemapRect?
    @State private var tooltipPosition: CGPoint = .zero
    @State private var lastHoverPosition: CGPoint = .zero
    @State private var rendering: TreemapRendering?
    @State private var isRendering = false
    @State private var isStopped = false
    @State private var drawRequest = 0
    @State private var requestedLayout: TreemapLayoutKey?

    var body: some View {
        GeometryReader { geometry in
            let layoutKey = TreemapLayoutKey(
                nodeID: node.id,
                size: geometry.size,
                sizeThreshold: viewModel.sizeThreshold,
                revision: revision,
                palette: viewModel.colorPalette
            )
            let renderKey = TreemapRenderKey(
                layout: layoutKey,
                scale: displayScale,
                highlight: ChartHighlight(
                    selectedExtension: viewModel.selectedExtension,
                    searchQuery: viewModel.searchQuery,
                    selectedCategory: layoutKey.palette == .cleanupGuidance ? viewModel.selectedCategory : nil
                ),
                isStopped: isStopped,
                drawRequest: drawRequest
            )
            // Only interact with a picture that actually shows the current folder.
            let rects = rendering?.layout == layoutKey ? rendering?.rects ?? [] : []
            let clickedRect = rects.last(where: { $0.rect.contains(lastHoverPosition) })

            ZStack {
                if let rendering, !isStopped {
                    Image(decorative: rendering.image.image, scale: rendering.image.scale)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .opacity(rendering.layout == layoutKey ? 1 : 0.35)
                        .allowsHitTesting(false)
                }

                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        if let rect = rects.last(where: { $0.rect.contains(location) }) {
                            viewModel.navigateTo(node: rect.node)
                        }
                    }
                    .onDrag {
                        if let hovered = hoveredRect {
                            return NSItemProvider(object: hovered.node.url as NSURL)
                        }
                        return NSItemProvider()
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            lastHoverPosition = location
                            if let rect = rects.last(where: { $0.rect.contains(location) }) {
                                if hoveredRect?.id != rect.id || hoveredRect?.node.id != rect.node.id {
                                    hoveredRect = rect
                                }
                                tooltipPosition = location
                            } else if hoveredRect != nil {
                                hoveredRect = nil
                            }
                        case .ended:
                            hoveredRect = nil
                        }
                    }
                    .contextMenu {
                        if let hovered = clickedRect {
                            Text(hovered.node.displayName)
                                .font(.headline)

                            Divider()

                            Button("Open") {
                                viewModel.openFile(node: hovered.node)
                            }

                            Button("Reveal in Finder") {
                                viewModel.revealInFinder(node: hovered.node)
                            }

                            Button("Open Containing Folder") {
                                viewModel.openContainingFolder(node: hovered.node)
                            }

                            Button("Move to Trash") {
                                viewModel.moveToTrash(node: hovered.node)
                            }
                        } else {
                            Text("No item under mouse pointer")
                        }
                    }

                if let hovered = hoveredRect, !rects.isEmpty {
                    TreemapTooltip(rect: hovered)
                        .position(x: tooltipPosition.x + 10, y: tooltipPosition.y - 10)
                        .allowsHitTesting(false)
                }

                if isStopped {
                    ChartStoppedView {
                        isStopped = false
                        drawRequest += 1
                    }
                } else if isRendering {
                    VStack {
                        Spacer()
                        ChartProgressOverlay {
                            isStopped = true
                        }
                        .padding(.bottom, 40)
                    }
                }
            }
            .task(id: renderKey) {
                await render(key: renderKey)
            }
        }
        .background(Color.black.opacity(0.05))
        .onChange(of: revision) { _ in
            // The tree was replaced: old hover, tooltip and drag targets point at stale nodes.
            hoveredRect = nil
        }
        .onChange(of: node.id) { _ in
            // A new folder always gets drawn; "Stop" only applies to the folder it was pressed on.
            isStopped = false
            hoveredRect = nil
        }
    }

    @MainActor
    private func render(key: TreemapRenderKey) async {
        if key.isStopped {
            isRendering = false
            hoveredRect = nil
            return
        }
        guard key.layout.size.width > 1, key.layout.size.height > 1 else { return }
        requestedLayout = key.layout
        if let rendering,
           rendering.layout == key.layout,
           rendering.highlight == key.highlight,
           rendering.image.scale == max(1, key.scale) {
            isRendering = false
            return
        }

        // Wait a moment so window resizing and typing in search don't start a redraw per keystroke.
        do {
            try await Task.sleep(nanoseconds: 120_000_000)
        } catch {
            return
        }
        isRendering = true

        let node = self.node
        let reusableRects = rendering?.layout == key.layout ? rendering?.rects : nil
        let cursor = reusableRects == nil ? viewModel.chartCursor(for: node) : nil
        do {
            let result = try await runChartWork {
                let rects = try reusableRects ?? TreemapLayoutEngine.layout(
                    node: node,
                    size: key.layout.size,
                    sizeThreshold: key.layout.sizeThreshold,
                    cursor: cursor
                )
                let image = try TreemapLayoutEngine.draw(
                    rects: rects,
                    size: key.layout.size,
                    scale: key.scale,
                    highlight: key.highlight
                )
                return (rects, image)
            }
            guard ChartRenderGate.accepts(
                rendered: key.layout,
                requested: requestedLayout,
                isCancelled: Task.isCancelled
            ), key.layout.revision == viewModel.treeRevision else { return }
            if rendering?.layout != key.layout {
                hoveredRect = nil
            }
            rendering = TreemapRendering(
                layout: key.layout,
                highlight: key.highlight,
                rects: result.0,
                image: result.1
            )
            isRendering = false
        } catch is CancellationError {
            // A newer request (another folder, a resize, or "Stop") replaced this one.
        } catch {
            isRendering = false
        }
    }
}

/// Layout and drawing for the treemap. Everything here is safe to run off the main thread.
enum TreemapLayoutEngine {
    static func layout(
        node: FileNode, size: CGSize, sizeThreshold: Int64, cursor: CleanupCursor? = nil
    ) throws -> [TreemapRect] {
        let rect = CGRect(origin: .zero, size: size)
        guard rect.width > 1, rect.height > 1 else { return [] }

        let maximumRectangles = 60_000
        let minimumExpandableArea: CGFloat = 120
        let maximumDepth = 64
        var result: [TreemapRect] = []
        result.reserveCapacity(min(4_096, maximumRectangles))
        var workCounter = 0

        func appendChildren(of parent: FileNode, in parentRect: CGRect, depth: Int, cursor: CleanupCursor?) throws {
            guard depth < maximumDepth,
                  result.count < maximumRectangles else {
                return
            }
            try ChartBitmap.checkCancellation(&workCounter, interval: 64)

            let availableRectangles = maximumRectangles - result.count
            guard availableRectangles > 0 else { return }

            var children: [FileNode] = []
            children.reserveCapacity(min(parent.children.count, availableRectangles))
            var eligibleTotalSize: Int64 = 0
            for child in parent.children where
                child.size > 0 &&
                (sizeThreshold == 0 || child.size >= sizeThreshold) {
                let (sum, overflow) = eligibleTotalSize.addingReportingOverflow(child.size)
                eligibleTotalSize = overflow ? Int64.max : sum
                if children.count < availableRectangles {
                    children.append(child)
                }
            }
            guard !children.isEmpty else {
                return
            }

            for layout in squarify(
                children: children,
                in: parentRect,
                totalSize: eligibleTotalSize
            ) {
                guard layout.rect.width >= 0.5,
                      layout.rect.height >= 0.5 else {
                    continue
                }

                let expands = layout.node.isDirectory &&
                    !layout.node.children.isEmpty &&
                    layout.rect.width * layout.rect.height >= minimumExpandableArea &&
                    result.count + 1 < maximumRectangles

                let inset: CGFloat = min(4, max(1.5, min(layout.rect.width, layout.rect.height) * 0.025))
                var childRect = layout.rect.insetBy(dx: inset, dy: inset)
                var headerHeight: CGFloat = 0
                if expands && layout.rect.height > 26 {
                    childRect.origin.y += 12
                    childRect.size.height -= 12
                    headerHeight = childRect.minY - layout.rect.minY
                }
                let hasChildren = expands && childRect.width > 2 && childRect.height > 2
                let childCursor = cursor?.child(layout.node)
                let category = childCursor?.category

                result.append(TreemapRect(
                    id: result.count,
                    node: layout.node,
                    rect: layout.rect,
                    color: category?.chartColor ?? FileTypeColors.chartColor(for: layout.node),
                    category: category,
                    depth: depth,
                    headerHeight: hasChildren ? headerHeight : 0
                ))

                guard hasChildren else { continue }
                try appendChildren(of: layout.node, in: childRect, depth: depth + 1, cursor: childCursor)
            }
        }

        try appendChildren(of: node, in: rect, depth: 0, cursor: cursor)
        return result
    }

    static func draw(
        rects: [TreemapRect],
        size: CGSize,
        scale: CGFloat,
        highlight: ChartHighlight
    ) throws -> RenderedChartImage {
        let label = ChartLabelStyle(size: 10, weight: .medium, color: CGColor(gray: 1, alpha: 1))
        let headerLabel = ChartLabelStyle(size: 9, weight: .semibold, color: CGColor(gray: 1, alpha: 1))
        let directoryStroke = CGColor(gray: 1, alpha: 0.55)
        let fileStroke = CGColor(gray: 1, alpha: 0.25)
        var workCounter = 0

        return try ChartBitmap.render(size: size, scale: scale) { context in
            for treemapRect in rects {
                try ChartBitmap.checkCancellation(&workCounter)
                let node = treemapRect.node
                let isDirectory = node.isDirectory

                var opacity: CGFloat = 1
                if let selectedCategory = highlight.selectedCategory {
                    if treemapRect.category != selectedCategory {
                        opacity = isDirectory ? 0.45 : 0.12
                    }
                } else if let selectedExtension = highlight.selectedExtension {
                    if isDirectory {
                        opacity = 0.45
                    } else if (node.extension?.lowercased() ?? "") != selectedExtension {
                        opacity = 0.12
                    }
                } else if !highlight.searchQuery.isEmpty {
                    if isDirectory {
                        opacity = 0.45
                    } else if !node.displayName.localizedCaseInsensitiveContains(highlight.searchQuery),
                              !node.path.localizedCaseInsensitiveContains(highlight.searchQuery) {
                        opacity = 0.12
                    }
                }
                context.setAlpha(opacity)

                context.setFillColor(treemapRect.color.cgColor(alpha: isDirectory ? 0.72 : 1))
                context.fill(treemapRect.rect)

                context.setStrokeColor(isDirectory ? directoryStroke : fileStroke)
                context.setLineWidth(isDirectory ? 1.25 : 0.5)
                context.stroke(treemapRect.rect.insetBy(dx: 0.5, dy: 0.5))

                if treemapRect.headerHeight > 0 {
                    // Expanded folder: its title goes in the strip above its children.
                    let rect = treemapRect.rect
                    if rect.width > 24 {
                        headerLabel.drawLeading(
                            node.displayName,
                            in: context,
                            x: rect.minX + 4,
                            centerY: rect.minY + treemapRect.headerHeight / 2,
                            maxWidth: rect.width - 8
                        )
                    }
                } else if treemapRect.rect.width > 70 && treemapRect.rect.height > 25 {
                    label.draw(
                        node.displayName,
                        in: context,
                        center: CGPoint(x: treemapRect.rect.midX, y: treemapRect.rect.midY),
                        maxWidth: treemapRect.rect.width - 6
                    )
                }
            }
        }
    }

    private static func squarify(
        children: [FileNode],
        in rect: CGRect,
        totalSize: Int64
    ) -> [NodeLayout] {
        let sorted = children.filter { $0.size > 0 }.sorted { $0.size > $1.size }
        guard totalSize > 0, rect.width > 0, rect.height > 0 else { return [] }

        let scale = (rect.width * rect.height) / CGFloat(totalSize)
        let items = sorted.map { WeightedNode(node: $0, area: CGFloat($0.size) * scale) }
        var itemIndex = 0
        var remainingRect = rect
        var layouts: [NodeLayout] = []

        while itemIndex < items.count && remainingRect.width > 0 && remainingRect.height > 0 {
            var row: [WeightedNode] = []
            let shortSide = min(remainingRect.width, remainingRect.height)
            var rowMetrics = SquarifyRowMetrics()

            while itemIndex < items.count {
                let next = items[itemIndex]
                let candidateMetrics = rowMetrics.adding(next.area)
                if row.isEmpty ||
                   candidateMetrics.worstRatio(shortSide: shortSide) <=
                    rowMetrics.worstRatio(shortSide: shortSide) {
                    row.append(next)
                    rowMetrics = candidateMetrics
                    itemIndex += 1
                } else {
                    break
                }
            }

            let laidOut = layout(row: row, in: remainingRect)
            layouts.append(contentsOf: laidOut.layouts)
            remainingRect = laidOut.remainder
        }

        return layouts
    }

    private static func layout(row: [WeightedNode], in rect: CGRect) -> (layouts: [NodeLayout], remainder: CGRect) {
        guard !row.isEmpty else { return ([], rect) }
        let rowArea = row.reduce(CGFloat(0)) { $0 + $1.area }
        var layouts: [NodeLayout] = []

        if rect.width >= rect.height {
            let columnWidth = min(rect.width, rowArea / rect.height)
            guard columnWidth > 0 else { return ([], rect) }
            var y = rect.minY
            for (index, item) in row.enumerated() {
                let height = index == row.count - 1
                    ? max(0, rect.maxY - y)
                    : item.area / columnWidth
                layouts.append(NodeLayout(
                    node: item.node,
                    rect: CGRect(x: rect.minX, y: y, width: columnWidth, height: height)
                ))
                y += height
            }
            return (
                layouts,
                CGRect(
                    x: rect.minX + columnWidth,
                    y: rect.minY,
                    width: max(0, rect.width - columnWidth),
                    height: rect.height
                )
            )
        }

        let rowHeight = min(rect.height, rowArea / rect.width)
        guard rowHeight > 0 else { return ([], rect) }
        var x = rect.minX
        for (index, item) in row.enumerated() {
            let width = index == row.count - 1
                ? max(0, rect.maxX - x)
                : item.area / rowHeight
            layouts.append(NodeLayout(
                node: item.node,
                rect: CGRect(x: x, y: rect.minY, width: width, height: rowHeight)
            ))
            x += width
        }
        return (
            layouts,
            CGRect(
                x: rect.minX,
                y: rect.minY + rowHeight,
                width: rect.width,
                height: max(0, rect.height - rowHeight)
            )
        )
    }
}

struct TreemapRect: Identifiable, Sendable {
    let id: Int
    let node: FileNode
    let rect: CGRect
    let color: ChartColor
    let category: CleanupCategory?
    let depth: Int
    /// Height of the title strip above this folder's children; 0 when it shows no children.
    var headerHeight: CGFloat = 0
}

private struct WeightedNode {
    let node: FileNode
    let area: CGFloat
}

private struct SquarifyRowMetrics {
    var sum: CGFloat = 0
    var minimum: CGFloat = .infinity
    var maximum: CGFloat = 0

    func adding(_ area: CGFloat) -> SquarifyRowMetrics {
        SquarifyRowMetrics(
            sum: sum + area,
            minimum: min(minimum, area),
            maximum: max(maximum, area)
        )
    }

    func worstRatio(shortSide: CGFloat) -> CGFloat {
        guard sum > 0, minimum > 0, shortSide > 0 else { return .infinity }
        let sideSquared = shortSide * shortSide
        let sumSquared = sum * sum
        return max(
            sideSquared * maximum / sumSquared,
            sumSquared / (sideSquared * minimum)
        )
    }
}

private struct NodeLayout {
    let node: FileNode
    let rect: CGRect
}

struct TreemapTooltip: View {
    let rect: TreemapRect

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(rect.node.displayName)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)

            Text(rect.node.formattedSize)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            if rect.node.isDirectory {
                Text("\(rect.node.children.count) items")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            GuidanceDetails(node: rect.node)
        }
        .padding(8)
        .background(.ultraThinMaterial)
        .cornerRadius(6)
        .shadow(radius: 4)
        .frame(maxWidth: 200)
    }
}
