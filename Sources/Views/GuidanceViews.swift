// Disk Inventory Zed — cleanup guidance
// Licensed under GPL-3.0-or-later.

import SwiftUI

struct GuidanceLabel: View {
    let category: CleanupCategory

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: category.symbol)
                .foregroundStyle(category.color)
                .accessibilityHidden(true)
            Text(category.label)
                .fontWeight(.semibold)
        }
    }
}

extension CleanupMetadata {
    var explanation: String {
        var lines = [String]()
        if let inheritedFrom { lines.append("Inherited from \(inheritedFrom)") }
        lines.append(reason)
        lines.append(consequence)
        return lines.joined(separator: "\n")
    }
}

extension FileNode {
    var scanFlags: String {
        var flags = [String]()
        if isSymbolicLink { flags.append("Symbolic link") }
        if isPackage { flags.append("Package") }
        if isUnreadable { flags.append("Unreadable") }
        return flags.joined(separator: " · ")
    }
}

struct ItemIcon: View {
    let node: FileNode
    let symbol: String
    var cursor: CleanupCursor?
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        if viewModel.colorPalette != .cleanupGuidance {
            Image(systemName: symbol)
                .foregroundStyle(FileTypeColors.color(for: node))
        } else {
            let metadata = cursor?.metadata ?? viewModel.cleanupMetadata(for: node)
            let help = [node.scanFlags, metadata?.category.label, metadata?.explanation]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            Image(systemName: symbol)
                .foregroundStyle(viewModel.colorPalette.color(for: node, category: metadata?.category))
                .accessibilityLabel(help.isEmpty ? node.displayName : help)
                .help(help)
        }
    }
}

extension CleanupCategory {
    var meaning: String {
        switch self {
        case .regenerable: return "Likely reproducible. Rebuilding can take time, tools or downloads."
        case .review: return "Check the purpose and whether another copy is available."
        case .manageThroughApp: return "Use the owning application's storage or cleanup controls."
        case .preserve: return "Potentially irreplaceable data, history or system state."
        case .unknown: return "No reliable match from the available metadata."
        }
    }
}

struct GuidanceDetails: View {
    let node: FileNode
    @EnvironmentObject private var viewModel: AppViewModel

    var body: some View {
        if viewModel.colorPalette == .cleanupGuidance {
            VStack(alignment: .leading, spacing: 3) {
                if !node.scanFlags.isEmpty {
                    Text(node.scanFlags).fontWeight(.medium)
                }
                if let metadata = viewModel.cleanupMetadata(for: node) {
                    GuidanceLabel(category: metadata.category)
                    Text(metadata.explanation)
                }
            }
            .font(.system(size: 11))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }
}
