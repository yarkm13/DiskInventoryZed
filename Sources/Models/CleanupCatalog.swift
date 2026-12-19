// Disk Inventory Zed
// Licensed under GPL-3.0-or-later.

import Foundation

enum CleanupCategory: String, CaseIterable, Decodable, Sendable {
    case regenerable, review
    case manageThroughApp = "manage_through_app"
    case preserve, unknown

    fileprivate var precedence: Int {
        switch self {
        case .preserve: return 4
        case .manageThroughApp: return 3
        case .review: return 2
        case .regenerable: return 1
        case .unknown: return 0
        }
    }
}

/// One immutable, validated rule set shared across scan revisions and palettes.
final class CleanupCatalog: Sendable {
    let version: Int
    let rules: [CleanupRule]

    static let bundled: CleanupCatalog? = {
        // SwiftPM's generated Bundle.module traps when the resource bundle is
        // missing. Locate it beside the executable or XCTest bundle instead.
        // A packaged app must use its own signed resource exclusively.
        let bundle: Bundle?
        if Bundle.main.bundleURL.pathExtension == "app" {
            bundle = .main
        } else {
            let owner = Bundle(for: CleanupCatalog.self)
            let products = owner.bundleURL.pathExtension == "xctest"
                ? owner.bundleURL.deletingLastPathComponent()
                : Bundle.main.bundleURL
            bundle = Bundle(url: products.appendingPathComponent("DiskInventoryZed_DiskInventoryZed.bundle"))
        }
        guard let url = bundle?.url(forResource: "CleanupRules", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? CleanupCatalog(data: data)
    }()

    init(data: Data) throws {
        struct Document: Decodable {
            let version: Int
            let rules: [CleanupRule]
        }
        let document = try JSONDecoder().decode(Document.self, from: data)
        var ids = Set<String>()
        guard document.version > 0, !document.rules.isEmpty,
              document.rules.allSatisfy({ $0.isValid && ids.insert($0.id).inserted })
        else { throw CatalogError.invalidRule }
        version = document.version
        rules = document.rules.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.category != rhs.category { return lhs.category.precedence > rhs.category.precedence }
            return lhs.id < rhs.id
        }
    }
}

private enum CatalogError: Error { case invalidRule, invalidMatcher }

final class CleanupRule: Decodable, Sendable {
    enum Scope: String, Decodable, Sendable { case item, subtree }
    enum Kind: String, Decodable, Sendable { case directory, file, package }

    let id: String
    let category: CleanupCategory
    let kind: Kind
    let scope: Scope
    let match: Matcher
    let priority: Int
    let reason: String
    let consequence: String

    fileprivate var isValid: Bool {
        guard category != .unknown,
              !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }),
              !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !consequence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              kind != .file || scope == .item,
              kind == .file || category != .regenerable || scope == .subtree
        else { return false }
        switch match {
        case .suffix(_, let directory): return kind == .package || (kind == .file && directory != nil)
        case .name(_, let sibling): return category != .regenerable || sibling != nil
        case .homePath: return true
        }
    }

    enum Matcher: Decodable, Sendable {
        case homePath(String, name: String)
        case name(String, siblingFile: String?)
        case suffix(String, homeDirectory: String?)

        // Keep unknown keys visible so a typo cannot silently drop a condition.
        private struct Key: CodingKey, ExpressibleByStringLiteral {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init(stringLiteral value: String) { stringValue = value }
            init?(intValue: Int) { nil }
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Key.self)
            func valid(_ component: String) -> Bool {
                !component.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                    component != "." && component != ".." &&
                    !component.contains("/") && !component.contains("\0")
            }
            func components(_ key: Key) throws -> [String] {
                let parts = try values.decode([String].self, forKey: key)
                guard !parts.isEmpty, parts.allSatisfy(valid) else { throw CatalogError.invalidMatcher }
                return parts
            }
            switch values.allKeys.map(\.stringValue).sorted() {
            case ["homePath"]:
                let path = try components("homePath")
                guard let name = path.last else { throw CatalogError.invalidMatcher }
                self = .homePath(path.joined(separator: "/"), name: name)
            case ["name"], ["name", "siblingFile"]:
                let name = try values.decode(String.self, forKey: "name")
                let sibling = values.contains("siblingFile") ? try values.decode(String.self, forKey: "siblingFile") : nil
                guard valid(name), sibling.map(valid) ?? true, sibling != name else { throw CatalogError.invalidMatcher }
                self = .name(name, siblingFile: sibling)
            case ["extension"], ["extension", "homeDirectory"]:
                let ext = try values.decode(String.self, forKey: "extension")
                guard !ext.isEmpty, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
                else { throw CatalogError.invalidMatcher }
                let directory = values.contains("homeDirectory")
                    ? try components("homeDirectory").joined(separator: "/") : nil
                self = .suffix(ext.lowercased(), homeDirectory: directory)
            default:
                throw CatalogError.invalidMatcher
            }
        }
    }
}
