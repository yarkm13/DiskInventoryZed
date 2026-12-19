# Adding cleanup rules

Edit [CleanupRules.json](../Sources/Resources/CleanupRules.json) and increment
the positive integer `version` for every change. Edit the source file before
building. Both SwiftPM and the packaged app load a bundled copy once per run.
A missing or invalid document disables guidance for that run.

Each entry needs a unique stable `id` (ASCII letters, digits, dot, hyphen or
underscore), a `category`, a `kind` (`directory`, `file` or `package`),
a `scope` (`item` or `subtree`), a `match`, an integer `priority`, a short
`reason` explaining the evidence and a `consequence` describing the risk
or rebuild cost. Keep both sentences meaningful when read from a descendant.

The existing `swiftpm.build` rule identifies a build folder by the Swift
package manifest beside it.

```json
{
  "id": "swiftpm.build",
  "category": "regenerable",
  "kind": "directory",
  "scope": "subtree",
  "match": { "name": ".build", "siblingFile": "Package.swift" },
  "priority": 100,
  "reason": "This .build folder sits beside a Swift package manifest.",
  "consequence": "Swift may need to download dependencies and rebuild. Check for local edits in dependency checkouts."
}
```

Scanning a Swift project can match its `.build` folder. Scanning just that
folder leaves the sibling manifest outside the scan, so this rule cannot
match. Excluded folders and files provide no evidence.

## Matchers

Use exactly one of these field combinations in `match`. Components are
literal and case-sensitive. Slashes, empty components, `.` and `..` are invalid.
Only extensions ignore case.
Paths start at the current user's home, independent of the scan root.

| Match fields | Required evidence |
| --- | --- |
| `homePath` | An array of components including the item's exact name. |
| `name`, optionally `siblingFile` | The exact basename, optionally beside a scanned, readable regular file with that exact name. Regenerable rules using `name` always require this marker. |
| `extension`, optionally `homeDirectory` | An ASCII alphanumeric extension without a dot. Files require the exact home-relative parent component array. Packages can omit the parent and must carry the scanner's package flag, even when expanded. |

Rules cannot look up missing siblings, inspect contents or follow links.
Linked items and their descendants receive no direct matches. A previous
subtree match still applies to every scanned child, including links.

## Scope and conflicts

Higher priority wins. Ties favor `preserve`, `manage_through_app`, `review`,
then `regenerable`, then the lexically first ID. Leave `unknown` to the
evaluator. Files require `item` scope. A directory or package classified
as `regenerable` requires `subtree`. The first winning subtree rule from
the root overrides every nested rule. Keep its evidence narrow, especially
when edits or originals might be stored beside generated files.

## Fixtures

Add a synthetic positive and at least one near miss in
[CleanupResolverTests.swift](../Tests/CleanupResolverTests.swift).
Assert the winning ID and category. Change one piece of evidence at a time,
such as the parent, package flag, link flag or missing marker. For a subtree,
check a descendant with a competing rule and an unrelated sibling. Update
the expected version and run `swift test --filter CleanupResolverTests`.

For a manual check, quit the running app and run
`./build.sh && open ./DiskInventoryZed.app` from the repository root.
Recreate the examples in a temporary folder. For `.build`, turn on
**Show Hidden Files** and turn off **Skip Dev Folders** before scanning
the parent folder. Open **Cleanup** in the analysis sidebar and check
the category and explanation for both the match and the near miss.
