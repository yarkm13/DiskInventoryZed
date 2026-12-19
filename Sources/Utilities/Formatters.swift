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

import Foundation
import SwiftUI

enum ByteFormatter {
    static func string(from bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

enum ColorPalette: String, CaseIterable, Sendable {
    case fileType = "File Type"
    case cleanupGuidance = "Cleanup Guidance"

    func color(for node: FileNode, category: CleanupCategory?) -> Color {
        if self == .cleanupGuidance, let category { return category.color }
        return FileTypeColors.color(for: node)
    }
}

extension CleanupCategory {
    var label: String {
        switch self {
        case .regenerable: return "Regenerable"
        case .review: return "Review"
        case .manageThroughApp: return "Manage through app"
        case .preserve: return "Preserve"
        case .unknown: return "Unknown"
        }
    }

    var symbol: String {
        switch self {
        case .regenerable: return "arrow.triangle.2.circlepath"
        case .review: return "magnifyingglass"
        case .manageThroughApp: return "app.badge"
        case .preserve: return "lock.fill"
        case .unknown: return "questionmark.circle"
        }
    }

    // Opaque swatches with contrast for black chart labels and light or dark backgrounds.
    var chartColor: ChartColor {
        switch self {
        case .regenerable: return ChartColor(red: 0.06, green: 0.59, blue: 0.30)
        case .review: return ChartColor(red: 0.62, green: 0.52, blue: 0.02)
        case .manageThroughApp: return ChartColor(red: 0.87, green: 0.37, blue: 0.03)
        case .preserve: return ChartColor(red: 0.89, green: 0.23, blue: 0.27)
        case .unknown: return ChartColor(red: 0.51, green: 0.51, blue: 0.54)
        }
    }

    var color: Color { chartColor.color }
}

enum FileTypeColors {
    static func color(for node: FileNode) -> Color {
        chartColor(for: node).color
    }

    static func color(forExtension ext: String) -> Color {
        chartColor(forExtension: ext).color
    }

    /// Thread-safe color value, used by the charts when drawing off the main thread.
    static func chartColor(for node: FileNode) -> ChartColor {
        if node.isDirectory {
            return folderColor(for: node)
        }

        guard let ext = node.extension?.lowercased() else {
            return .gray
        }

        return chartColor(forExtension: ext)
    }

    static func chartColor(forExtension ext: String) -> ChartColor {
        let normalizedExt = ext.lowercased()
        switch normalizedExt {
        case "jpg", "jpeg", "png", "gif", "bmp", "tiff", "heic", "webp", "svg", "ico":
            return ChartColor(red: 0.35, green: 0.65, blue: 0.95)
        case "mp4", "mov", "avi", "mkv", "wmv", "flv", "webm", "m4v", "mpg", "mpeg":
            return ChartColor(red: 0.95, green: 0.35, blue: 0.55)
        case "mp3", "aac", "wav", "flac", "m4a", "ogg", "wma", "aiff":
            return ChartColor(red: 0.55, green: 0.35, blue: 0.95)
        case "pdf":
            return ChartColor(red: 0.95, green: 0.55, blue: 0.35)
        case "doc", "docx", "txt", "rtf", "pages", "md", "tex":
            return ChartColor(red: 0.35, green: 0.85, blue: 0.55)
        case "xls", "xlsx", "csv", "numbers":
            return ChartColor(red: 0.35, green: 0.95, blue: 0.65)
        case "ppt", "pptx", "keynote":
            return ChartColor(red: 0.95, green: 0.75, blue: 0.35)
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "dmg", "pkg":
            return ChartColor(red: 0.65, green: 0.65, blue: 0.65)
        case "app", "exe", "dll", "so", "dylib":
            return ChartColor(red: 0.75, green: 0.55, blue: 0.95)
        case "swift", "c", "cpp", "h", "m", "mm", "py", "js", "ts", "rb", "go", "rs", "java", "kt", "scala", "php", "html", "css", "xml", "json", "yaml", "toml":
            return ChartColor(red: 0.35, green: 0.75, blue: 0.95)
        default:
            return hashColor(for: normalizedExt)
        }
    }

    private static let folderColors: [ChartColor] = [
        ChartColor(red: 0.25, green: 0.55, blue: 0.85),
        ChartColor(red: 0.25, green: 0.75, blue: 0.55),
        ChartColor(red: 0.85, green: 0.55, blue: 0.25),
        ChartColor(red: 0.75, green: 0.25, blue: 0.55),
        ChartColor(red: 0.55, green: 0.25, blue: 0.85),
    ]

    private static func folderColor(for node: FileNode) -> ChartColor {
        // Swift's randomized Hashable seed makes colors jump between launches, and
        // abs(Int.min) can trap. A small stable hash avoids both problems.
        let index = Int(stableHash(for: node.path) % UInt64(folderColors.count))
        return folderColors[index]
    }

    private static func hashColor(for string: String) -> ChartColor {
        let hash = stableHash(for: string)
        let hue = Double(hash % 360) / 360.0
        return ChartColor(hue: hue, saturation: 0.6, brightness: 0.85)
    }

    private static func stableHash(for string: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }
}
