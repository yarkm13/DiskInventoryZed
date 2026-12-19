// Disk Inventory Zed — a modern, fast, native disk usage visualizer
// https://github.com/mattivan/DiskInventoryZed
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

import SwiftUI

/// Inputs that change the geometry of the sunburst.
struct SunburstLayoutKey: Equatable, Sendable {
    let nodeID: String
    let size: CGSize
    let sizeThreshold: Int64
    /// Identifies the committed tree, so an edited folder with the same ID never reuses old geometry.
    let revision: Int
    var palette: ColorPalette = .fileType
}

/// Everything that changes what the sunburst looks like.
private struct SunburstRenderKey: Equatable {
    let layout: SunburstLayoutKey
    let scale: CGFloat
    let highlight: ChartHighlight
    let isStopped: Bool
    let drawRequest: Int
}

private struct SunburstRendering {
    let layout: SunburstLayoutKey
    let highlight: ChartHighlight
    let slices: [SunburstSlice]
    let image: RenderedChartImage
}

struct SunburstChartView: View {
    let node: FileNode
    let revision: Int
    @EnvironmentObject var viewModel: AppViewModel
    @Environment(\.displayScale) private var displayScale
    @State private var hoveredNode: FileNode?
    @State private var tooltipPosition: CGPoint = .zero
    @State private var lastHoverPosition: CGPoint = .zero
    @State private var rendering: SunburstRendering?
    @State private var isRendering = false
    @State private var isStopped = false
    @State private var drawRequest = 0
    @State private var requestedLayout: SunburstLayoutKey?

    var body: some View {
        GeometryReader { geometry in
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let layoutKey = SunburstLayoutKey(
                nodeID: node.id,
                size: geometry.size,
                sizeThreshold: viewModel.sizeThreshold,
                revision: revision,
                palette: viewModel.colorPalette
            )
            let renderKey = SunburstRenderKey(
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
            let slices = rendering?.layout == layoutKey ? rendering?.slices ?? [] : []
            let clickedNode = hitNode(at: lastHoverPosition, center: center, slices: slices)

            ZStack {
                if let rendering, !isStopped {
                    Image(decorative: rendering.image.image, scale: rendering.image.scale)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .opacity(rendering.layout == layoutKey ? 1 : 0.35)
                        .allowsHitTesting(false)
                }

                if !isStopped {
                    // The center represents the current folder itself.
                    ZStack {
                        Circle()
                            .fill(Color.secondary.opacity(0.15))
                        Text(node.displayName)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 70)
                    }
                    .frame(width: SunburstLayoutEngine.centerRadius * 2, height: SunburstLayoutEngine.centerRadius * 2)
                    .position(center)
                    .allowsHitTesting(false)
                }

                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        if let clicked = SunburstLayoutEngine.hitTest(location: location, center: center, slices: slices) {
                            viewModel.navigateTo(node: clicked.node)
                        }
                    }
                    .onDrag {
                        if let hovered = hoveredNode {
                            return NSItemProvider(object: hovered.url as NSURL)
                        }
                        return NSItemProvider()
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            lastHoverPosition = location
                            if let hit = hitNode(at: location, center: center, slices: slices) {
                                if hoveredNode?.id != hit.id {
                                    hoveredNode = hit
                                }
                                tooltipPosition = location
                            } else if hoveredNode != nil {
                                hoveredNode = nil
                            }
                        case .ended:
                            hoveredNode = nil
                        }
                    }
                    .contextMenu {
                        if let hovered = clickedNode {
                            Text(hovered.displayName)
                                .font(.headline)

                            Divider()

                            Button("Open") {
                                viewModel.openFile(node: hovered)
                            }

                            Button("Reveal in Finder") {
                                viewModel.revealInFinder(node: hovered)
                            }

                            Button("Open Containing Folder") {
                                viewModel.openContainingFolder(node: hovered)
                            }

                            Button("Move to Trash") {
                                viewModel.moveToTrash(node: hovered)
                            }

                            if hovered.isDirectory {
                                Divider()

                                Button("Scan This Folder") {
                                    viewModel.scan(url: hovered.url)
                                }
                            }
                        } else {
                            Text("No item under mouse pointer")
                        }
                    }

                if let hovered = hoveredNode, !isStopped {
                    SunburstTooltip(node: hovered)
                        .position(x: tooltipPosition.x + 10, y: tooltipPosition.y - 15)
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
        .background(Color.black.opacity(0.02))
        .onChange(of: revision) { _ in
            // The tree was replaced: old hover, tooltip and drag targets point at stale nodes.
            hoveredNode = nil
        }
        .onChange(of: node.id) { _ in
            // A new folder always gets drawn; "Stop" only applies to the folder it was pressed on.
            isStopped = false
            hoveredNode = nil
        }
    }

    /// The item under `location`: a ring slice, or the current folder when over the center circle.
    private func hitNode(at location: CGPoint, center: CGPoint, slices: [SunburstSlice]) -> FileNode? {
        if let slice = SunburstLayoutEngine.hitTest(location: location, center: center, slices: slices) {
            return slice.node
        }
        guard !isStopped else { return nil }
        let dx = location.x - center.x
        let dy = location.y - center.y
        return dx * dx + dy * dy <= SunburstLayoutEngine.centerRadius * SunburstLayoutEngine.centerRadius ? node : nil
    }

    @MainActor
    private func render(key: SunburstRenderKey) async {
        if key.isStopped {
            isRendering = false
            hoveredNode = nil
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
        let reusableSlices = rendering?.layout == key.layout ? rendering?.slices : nil
        let cursor = reusableSlices == nil ? viewModel.chartCursor(for: node) : nil
        do {
            let result = try await runChartWork {
                let center = CGPoint(x: key.layout.size.width / 2, y: key.layout.size.height / 2)
                let slices = try reusableSlices ?? SunburstLayoutEngine.layout(
                    node: node,
                    sizeThreshold: key.layout.sizeThreshold,
                    cursor: cursor
                )
                let image = try SunburstLayoutEngine.draw(
                    slices: slices,
                    center: center,
                    size: key.layout.size,
                    scale: key.scale,
                    highlight: key.highlight
                )
                return (slices, image)
            }
            guard ChartRenderGate.accepts(
                rendered: key.layout,
                requested: requestedLayout,
                isCancelled: Task.isCancelled
            ), key.layout.revision == viewModel.treeRevision else { return }
            if rendering?.layout != key.layout {
                hoveredNode = nil
            }
            rendering = SunburstRendering(
                layout: key.layout,
                highlight: key.highlight,
                slices: result.0,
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

/// Layout, drawing and hit testing for the sunburst. Safe to run off the main thread.
enum SunburstLayoutEngine {
    /// Radius of the circle in the middle that stands for the current folder.
    static let centerRadius: CGFloat = 40

    static func layout(node: FileNode, sizeThreshold: Int64, cursor: CleanupCursor? = nil) throws -> [SunburstSlice] {
        var slices: [SunburstSlice] = []
        var workCounter = 0

        let maxDepth = 3
        let ringWidth = 50.0
        let baseRadius = 45.0

        func processNodeChildren(parent: FileNode, depth: Int, startAngle: Double, endAngle: Double, cursor: CleanupCursor?) throws {
            guard depth < maxDepth else { return }
            try ChartBitmap.checkCancellation(&workCounter, interval: 64)

            let children = parent.children.filter { child in
                !(sizeThreshold > 0 && child.size < sizeThreshold)
            }

            guard !children.isEmpty else { return }
            let parentSize = children.reduce(Int64(0)) { $0 + $1.size }
            guard parentSize > 0 else { return }

            var currentAngle = startAngle
            let totalSpan = endAngle - startAngle

            let innerRadius = baseRadius + Double(depth) * ringWidth
            let outerRadius = innerRadius + ringWidth - 4.0

            for child in children {
                let proportion = Double(child.size) / Double(parentSize)
                let span = proportion * totalSpan
                let nextAngle = currentAngle + span

                // Only draw visible slices (> 0.5 degrees)
                if span > 0.5 {
                    let childCursor = cursor?.child(child)
                    let category = childCursor?.category
                    slices.append(SunburstSlice(
                        id: slices.count,
                        node: child,
                        startAngle: currentAngle,
                        endAngle: nextAngle,
                        innerRadius: innerRadius,
                        outerRadius: outerRadius,
                        color: category?.chartColor ?? FileTypeColors.chartColor(for: child),
                        category: category
                    ))

                    if child.isDirectory {
                        try processNodeChildren(
                            parent: child, depth: depth + 1, startAngle: currentAngle,
                            endAngle: nextAngle, cursor: childCursor
                        )
                    }
                }
                currentAngle = nextAngle
            }
        }

        try processNodeChildren(parent: node, depth: 0, startAngle: 0.0, endAngle: 360.0, cursor: cursor)
        return slices
    }

    static func draw(
        slices: [SunburstSlice],
        center: CGPoint,
        size: CGSize,
        scale: CGFloat,
        highlight: ChartHighlight
    ) throws -> RenderedChartImage {
        let label = ChartLabelStyle(size: 8, weight: .medium, color: CGColor(gray: 1, alpha: 1))
        let stroke = CGColor(gray: 0, alpha: 0.15)
        var workCounter = 0

        return try ChartBitmap.render(size: size, scale: scale) { context in
            for slice in slices {
                try ChartBitmap.checkCancellation(&workCounter)

                var opacity: CGFloat = 1
                if let selectedCategory = highlight.selectedCategory {
                    if slice.category != selectedCategory { opacity = 0.15 }
                } else if let selectedExtension = highlight.selectedExtension {
                    if (slice.node.extension?.lowercased() ?? "") != selectedExtension {
                        opacity = 0.15
                    }
                } else if !highlight.searchQuery.isEmpty {
                    if !slice.node.displayName.localizedCaseInsensitiveContains(highlight.searchQuery) {
                        opacity = 0.15
                    }
                }
                context.setAlpha(opacity)

                let path = arcPath(center: center, slice: slice)
                context.addPath(path)
                context.setFillColor(slice.color.cgColor())
                context.fillPath()

                context.addPath(path)
                context.setStrokeColor(stroke)
                context.setLineWidth(0.5)
                context.strokePath()

                let midAngle = (slice.startAngle + slice.endAngle) / 2.0
                let midRadius = (slice.innerRadius + slice.outerRadius) / 2.0
                let midRad = midAngle * .pi / 180.0
                let angularSpan = slice.endAngle - slice.startAngle
                let radialSpan = slice.outerRadius - slice.innerRadius
                let arcLength = angularSpan * .pi / 180.0 * midRadius

                if arcLength > 40 && radialSpan > 20 {
                    label.draw(
                        slice.node.displayName,
                        in: context,
                        center: CGPoint(
                            x: center.x + CGFloat(cos(midRad) * midRadius),
                            y: center.y + CGFloat(sin(midRad) * midRadius)
                        ),
                        maxWidth: CGFloat(min(120, max(arcLength, radialSpan)))
                    )
                }
            }
        }
    }

    private static func arcPath(center: CGPoint, slice: SunburstSlice) -> CGPath {
        let path = CGMutablePath()
        let startRad = slice.startAngle * .pi / 180.0
        let endRad = slice.endAngle * .pi / 180.0

        path.move(to: CGPoint(
            x: center.x + CGFloat(cos(startRad) * slice.outerRadius),
            y: center.y + CGFloat(sin(startRad) * slice.outerRadius)
        ))
        path.addArc(
            center: center,
            radius: CGFloat(slice.outerRadius),
            startAngle: CGFloat(startRad),
            endAngle: CGFloat(endRad),
            clockwise: false
        )
        path.addLine(to: CGPoint(
            x: center.x + CGFloat(cos(endRad) * slice.innerRadius),
            y: center.y + CGFloat(sin(endRad) * slice.innerRadius)
        ))
        path.addArc(
            center: center,
            radius: CGFloat(slice.innerRadius),
            startAngle: CGFloat(endRad),
            endAngle: CGFloat(startRad),
            clockwise: true
        )
        path.closeSubpath()
        return path
    }

    static func hitTest(location: CGPoint, center: CGPoint, slices: [SunburstSlice]) -> SunburstSlice? {
        let dx = Double(location.x - center.x)
        let dy = Double(location.y - center.y)
        let distance = sqrt(dx * dx + dy * dy)

        var angle = atan2(dy, dx) * 180.0 / .pi // -180 to 180
        if angle < 0 { angle += 360.0 }

        // Outer rings come last, so search backwards to hit them first.
        for slice in slices.reversed() {
            if distance >= slice.innerRadius && distance <= slice.outerRadius &&
               angle >= slice.startAngle && angle <= slice.endAngle {
                return slice
            }
        }
        return nil
    }
}

struct SunburstSlice: Identifiable, Sendable {
    let id: Int
    let node: FileNode
    let startAngle: Double
    let endAngle: Double
    let innerRadius: Double
    let outerRadius: Double
    let color: ChartColor
    let category: CleanupCategory?
}

struct SunburstTooltip: View {
    let node: FileNode

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(node.displayName)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)

            Text(node.formattedSize)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            if node.isDirectory {
                Text("\(node.children.count) items")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else if let ext = node.extension {
                Text("Type: \(ext.uppercased())")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            GuidanceDetails(node: node)
        }
        .padding(8)
        .background(.ultraThinMaterial)
        .cornerRadius(6)
        .shadow(radius: 4)
        .frame(maxWidth: 200)
    }
}
