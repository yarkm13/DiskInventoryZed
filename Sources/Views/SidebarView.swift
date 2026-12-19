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

import SwiftUI

/// OutlineGroup requests the children of expanded folders. Resolve those
/// edges lazily from their parent, without building a parallel folder tree.
private struct OutlineFolder: Identifiable {
    let node: FileNode
    let cursor: CleanupCursor?
    var id: String { node.id }

    var children: LazyMapCollection<[FileNode], OutlineFolder>? {
        node.directoryChildren?.lazy.map { child in
            OutlineFolder(node: child, cursor: cursor?.child(child))
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject var viewModel: AppViewModel
    
    var body: some View {
        List(selection: selectedNodeBinding) {
            if let root = viewModel.rootNode {
                Section("Scanned Location") {
                    let folder = OutlineFolder(node: root, cursor: viewModel.cleanupResolver?.cursor(for: root))
                    OutlineGroup(folder, children: \.children) { entry in
                        SidebarRow(node: entry.node, cursor: entry.cursor)
                    }
                }
            }
            
            Section("Scan Options") {
                Toggle(isOn: $viewModel.skipDeveloperFolders) {
                    Label("Skip Dev Folders", systemImage: "folder.badge.minus")
                }
                .help("Optionally skip node_modules, source-control metadata, build output, and DerivedData.")
                
                Toggle(isOn: $viewModel.showHiddenFiles) {
                    Label("Show Hidden Files", systemImage: "eye")
                }
                .help("Show hidden files and folders (files starting with a dot).")
                
                Toggle(isOn: $viewModel.showPackageContents) {
                    Label("Show Package Contents", systemImage: "shippingbox")
                }
                .help("Show contents of app bundles (.app) and other packages. When off, packages are treated as single files.")
                
                Toggle(isOn: $viewModel.followSymlinks) {
                    Label("Follow Symlinks", systemImage: "arrow.branch")
                }
                .help("Follow symbolic links instead of treating them as files. Be careful — this can cause infinite loops with circular links.")
            }
            
            Section("Quick Access") {
                QuickAccessItem(title: "Home", path: FileManager.default.homeDirectoryForCurrentUser, icon: "house")
                QuickAccessItem(title: "Applications", path: URL(fileURLWithPath: "/Applications"), icon: "app")
                QuickAccessItem(title: "Documents", path: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first, icon: "doc.text")
                QuickAccessItem(title: "Downloads", path: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first, icon: "arrow.down.circle")
                QuickAccessItem(title: "Desktop", path: FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first, icon: "desktopcomputer")
            }
            
            Section("Volumes") {
                ForEach(mountedVolumes) { volume in
                    VolumeAccessItem(volume: volume)
                }
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 200, idealWidth: 250)
    }
    
    private var selectedNodeBinding: Binding<FileNode?> {
        Binding(
            get: { viewModel.currentNode },
            set: { node in
                if let node = node {
                    viewModel.navigateTo(node: node)
                }
            }
        )
    }
    
    private var mountedVolumes: [MountedVolume] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeIsLocalKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let name = values.volumeName else { return nil }
            let totalCapacity = Int64(values.volumeTotalCapacity ?? 0)
            let availableCapacity = values.volumeAvailableCapacityForImportantUsage ??
                Int64(values.volumeAvailableCapacity ?? 0)
            return MountedVolume(
                url: url,
                name: name,
                isLocal: values.volumeIsLocal ?? true,
                totalCapacity: totalCapacity,
                availableCapacity: availableCapacity
            )
        }
    }
}

private struct MountedVolume: Identifiable {
    var id: String { url.path }
    let url: URL
    let name: String
    let isLocal: Bool
    let totalCapacity: Int64
    let availableCapacity: Int64
}

private struct VolumeAccessItem: View {
    @EnvironmentObject var viewModel: AppViewModel
    let volume: MountedVolume

    var body: some View {
        Button {
            viewModel.scan(url: volume.url)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: volume.isLocal ? "internaldrive" : "externaldrive.connected.to.line.below")
                VStack(alignment: .leading, spacing: 1) {
                    Text(volume.name)
                        .lineLimit(1)
                    if volume.totalCapacity > 0 {
                        Text("\(ByteFormatter.string(from: volume.availableCapacity)) free of \(ByteFormatter.string(from: volume.totalCapacity))")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .help("Scan \(volume.url.path)")
    }
}

struct SidebarRow: View {
    @EnvironmentObject var viewModel: AppViewModel
    let node: FileNode
    let cursor: CleanupCursor?
    
    var body: some View {
        HStack {
            ItemIcon(node: node, symbol: "folder", cursor: cursor)
            
            Text(node.displayName)
                .lineLimit(1)
            
            Spacer()
            
            Text(node.formattedSize)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .tag(node)
        .contextMenu {
            Button("Drill In") {
                viewModel.navigateTo(node: node)
            }
            
            Divider()
            
            Button("Open Folder") {
                viewModel.openFile(node: node)
            }
            
            Button("Reveal in Finder") {
                viewModel.revealInFinder(node: node)
            }
            
            Button("Open Containing Folder") {
                viewModel.openContainingFolder(node: node)
            }

            Button("Move to Trash") {
                viewModel.moveToTrash(node: node)
            }
            .disabled(viewModel.isScanning)
            
            Divider()
            
            Button("Scan This Folder") {
                viewModel.scan(url: node.url)
            }
        }
    }
}

struct QuickAccessItem: View {
    @EnvironmentObject var viewModel: AppViewModel
    let title: String
    let path: URL?
    let icon: String
    
    var body: some View {
        Button {
            if let path = path {
                viewModel.scan(url: path)
            }
        } label: {
            Label(title, systemImage: icon)
        }
        .buttonStyle(.plain)
        .disabled(path == nil)
    }
}
