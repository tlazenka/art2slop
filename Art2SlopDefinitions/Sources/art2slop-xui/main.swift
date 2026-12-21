import Foundation
import LibraryXUI
import SchemaCodegen
import XUI

/// art2slop-xui: exports the x-ui DSL in LibraryXUI to
/// Definitions/library.x-ui.json, after checking it against the schema.
/// `art2slop-codegen watch` runs it whenever a DSL file is saved.
///
///     swift run --package-path Art2SlopDefinitions art2slop-xui [--check] [--root <directory>]

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func run(_ arguments: [String]) -> Int32 {
    var arguments = arguments
    var root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    if let flag = arguments.firstIndex(of: "--root") {
        guard flag + 1 < arguments.count else {
            printError("usage: art2slop-xui [--check] [--root <Art2SlopDefinitions directory>]")
            return 2
        }
        root = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        arguments.removeSubrange(flag...(flag + 1))
    }
    let check = arguments == ["--check"]
    guard arguments.isEmpty || check else {
        printError("usage: art2slop-xui [--check] [--root <Art2SlopDefinitions directory>]")
        return 2
    }
    do {
        let document = try LibraryXUI.definition.document(paths: LibraryPaths.name(of:))
        let codegen = Codegen(root: root)
        try codegen.validate(document)
        let text = try XUIExport.canonicalJSON(document)
        let url = root.appendingPathComponent(Codegen.xuiPath)
        let current = try? String(contentsOf: url, encoding: .utf8)
        if check {
            if current == text {
                print("art2slop-xui: \(Codegen.xuiPath) matches the DSL")
                return 0
            }
            printError("art2slop-xui: \(Codegen.xuiPath) does not match the DSL; run `make export-art2slop-xui`")
            return 1
        }
        if current == text {
            print("art2slop-xui: \(Codegen.xuiPath) is up to date")
        } else {
            try Data(text.utf8).write(to: url, options: .atomic)
            print("art2slop-xui: wrote \(Codegen.xuiPath)")
        }
        return 0
    } catch {
        printError("art2slop-xui: \(error)")
        return 1
    }
}

exit(run(Array(CommandLine.arguments.dropFirst())))
