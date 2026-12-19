// Disk Inventory Zed — a modern, fast, native disk usage visualizer
//
// Copyright (C) 2026 Matt Ivan
// Licensed under GPL-3.0-or-later.
//
// Shared helpers that let the treemap and sunburst compute their layout and draw
// their pixels off the main thread, so the interface stays responsive on huge scans.

import AppKit
import CoreText
import SwiftUI

/// A plain RGB color that can be used both by SwiftUI and by Core Graphics on any thread.
struct ChartColor: Sendable, Equatable {
    let red: Double
    let green: Double
    let blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(hue: Double, saturation: Double, brightness: Double) {
        let h = (hue - hue.rounded(.down)) * 6
        let sector = Int(h) % 6
        let f = h - Double(Int(h))
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * f)
        let t = brightness * (1 - saturation * (1 - f))
        switch sector {
        case 0: self.init(red: brightness, green: t, blue: p)
        case 1: self.init(red: q, green: brightness, blue: p)
        case 2: self.init(red: p, green: brightness, blue: t)
        case 3: self.init(red: p, green: q, blue: brightness)
        case 4: self.init(red: t, green: p, blue: brightness)
        default: self.init(red: brightness, green: p, blue: q)
        }
    }

    static let gray = ChartColor(red: 0.56, green: 0.56, blue: 0.58)

    var color: Color { Color(red: red, green: green, blue: blue) }

    func cgColor(alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

/// What the charts dim or emphasize. Changing only this redraws pixels but keeps the layout.
struct ChartHighlight: Sendable, Equatable {
    let selectedExtension: String?
    let searchQuery: String
    let selectedCategory: CleanupCategory?

    init(selectedExtension: String?, searchQuery: String, selectedCategory: CleanupCategory? = nil) {
        self.selectedExtension = selectedExtension?.lowercased()
        self.searchQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        self.selectedCategory = selectedCategory
    }
}

/// A finished bitmap. CGImage is immutable, so sharing it across threads is safe.
struct RenderedChartImage: @unchecked Sendable {
    let image: CGImage
    let scale: CGFloat
}

enum ChartRenderError: Error {
    case bitmapUnavailable
}

enum ChartBitmap {
    /// Draws into an offscreen bitmap whose coordinate system matches SwiftUI's
    /// (points, origin at the top left, y pointing down).
    static func render(
        size: CGSize,
        scale: CGFloat,
        _ draw: (CGContext) throws -> Void
    ) throws -> RenderedChartImage {
        let scale = max(1, scale)
        let width = max(1, Int((size.width * scale).rounded(.up)))
        let height = max(1, Int((size.height * scale).rounded(.up)))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw ChartRenderError.bitmapUnavailable
        }

        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.setShouldSmoothFonts(false)

        try draw(context)

        guard let image = context.makeImage() else {
            throw ChartRenderError.bitmapUnavailable
        }
        return RenderedChartImage(image: image, scale: scale)
    }

    /// Throws `CancellationError` every `interval` calls once the surrounding task was cancelled.
    static func checkCancellation(_ counter: inout Int, interval: Int = 256) throws {
        counter += 1
        if counter % interval == 0 {
            try Task.checkCancellation()
        }
    }
}

/// Draws one centered, single-line label, truncated with an ellipsis to `maxWidth`.
struct ChartLabelStyle: @unchecked Sendable {
    private let attributes: [NSAttributedString.Key: Any]
    private let ellipsis: CTLine

    init(size: CGFloat, weight: NSFont.Weight, color: CGColor) {
        let font = NSFont.systemFont(ofSize: size, weight: weight) as CTFont
        attributes = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
    }

    func draw(_ string: String, in context: CGContext, center: CGPoint, maxWidth: CGFloat) {
        guard let (line, width, ascent, descent) = fittedLine(string, maxWidth: maxWidth) else { return }
        context.textPosition = CGPoint(x: center.x - width / 2, y: center.y + (ascent - descent) / 2)
        CTLineDraw(line, context)
    }

    /// Draws a left-aligned label starting at `x`, vertically centered on `centerY`.
    func drawLeading(_ string: String, in context: CGContext, x: CGFloat, centerY: CGFloat, maxWidth: CGFloat) {
        guard let (line, _, ascent, descent) = fittedLine(string, maxWidth: maxWidth) else { return }
        context.textPosition = CGPoint(x: x, y: centerY + (ascent - descent) / 2)
        CTLineDraw(line, context)
    }

    private func fittedLine(
        _ string: String,
        maxWidth: CGFloat
    ) -> (CTLine, CGFloat, CGFloat, CGFloat)? {
        guard maxWidth > 8 else { return nil }
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        if width > maxWidth {
            guard let truncated = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, ellipsis) else {
                return nil
            }
            line = truncated
            width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        }
        return (line, width, ascent, descent)
    }
}

/// Decides whether finished background chart work may replace what is on screen.
enum ChartRenderGate {
    /// A bitmap is accepted only if its layout is still the one most recently requested
    /// (same folder, size, threshold and tree revision) and the work was not cancelled.
    static func accepts<Key: Equatable>(rendered: Key, requested: Key?, isCancelled: Bool) -> Bool {
        !isCancelled && requested == rendered
    }
}

/// Runs heavy work on a background thread. Cancelling the calling task cancels the work too.
func runChartWork<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let task = Task.detached(priority: .userInitiated) {
        try work()
    }
    return try await withTaskCancellationHandler {
        try await task.value
    } onCancel: {
        task.cancel()
    }
}

/// Small floating panel shown while a chart is being prepared.
struct ChartProgressOverlay: View {
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Drawing chart…")
                .font(.callout)
            Button("Stop", action: onStop)
                .controlSize(.small)
                .help("Stop drawing. The rest of the app keeps working.")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 4)
    }
}

/// Shown after the user stopped drawing a chart.
struct ChartStoppedView: View {
    let onDraw: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "pause.circle")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("Drawing stopped")
                .font(.headline)
            Text("Pick another folder, switch to List view, or draw this chart now.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Draw Chart", action: onDraw)
        }
        .padding(24)
        .frame(maxWidth: 320)
    }
}
