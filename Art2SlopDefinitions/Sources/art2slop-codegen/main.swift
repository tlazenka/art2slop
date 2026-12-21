import Foundation
import SchemaCodegen

/// art2slop-codegen: writes the Swift generated from the definitions in
/// Art2SlopDefinitions, checks that it is current, or regenerates on every save.
///
///     swift run --package-path Art2SlopDefinitions art2slop-codegen generate
///     swift run --package-path Art2SlopDefinitions art2slop-codegen check
///     swift run --package-path Art2SlopDefinitions art2slop-codegen watch

let usage = """
usage: art2slop-codegen <command> [--root <Art2SlopDefinitions directory>]

commands:
  generate  Write Swift from the schema, x-ui, preview samples and analytics
            dictionary in Definitions.
  check     Exit with status 1 if a generated file is missing or out of date.
  watch     Regenerate whenever a definition is saved. A save of the x-ui DSL in
            Sources/LibraryXUI exports it to Definitions/library.x-ui.json first.

--root defaults to the package this tool was built from.
"""

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

/// The package this executable was built from: Sources/art2slop-codegen/main.swift is three levels down.
func defaultRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

func run(_ arguments: [String]) -> Int32 {
    var arguments = arguments
    var root = defaultRoot()
    if let flag = arguments.firstIndex(of: "--root") {
        guard flag + 1 < arguments.count else {
            printError(usage)
            return 2
        }
        root = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        arguments.removeSubrange(flag...(flag + 1))
    }
    guard arguments.count == 1 else {
        printError(usage)
        return 2
    }
    let codegen = Codegen(root: root)
    do {
        switch arguments[0] {
        case "generate":
            let written = try codegen.write()
            if written.isEmpty {
                print("art2slop-codegen: the generated files are up to date")
            }
            for path in written {
                print("art2slop-codegen: wrote \(path)")
            }
            return 0
        case "watch":
            return Watcher(root: root).run()
        case "check":
            let stale = try codegen.stalePaths()
            if stale.isEmpty {
                print("art2slop-codegen: the generated files are up to date")
                return 0
            }
            for path in stale {
                printError("art2slop-codegen: \(path) is out of date; run `make generate-art2slop`")
            }
            return 1
        default:
            printError(usage)
            return 2
        }
    } catch {
        printError("art2slop-codegen: \(error)")
        return 1
    }
}

exit(run(Array(CommandLine.arguments.dropFirst())))
