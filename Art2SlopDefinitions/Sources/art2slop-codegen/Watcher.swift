import Foundation
import SchemaCodegen

/// Regenerates whenever a definition is saved. A save of the x-ui DSL in
/// Sources/LibraryXUI exports it with art2slop-xui first; a save of the schema
/// regenerates the values and key paths, exports, then regenerates the rest.
/// The previews file it rewrites updates Xcode's canvas.
struct Watcher {
    let root: URL
    let codegen: Codegen
    /// How often files are compared. Polling works the same on macOS and Linux.
    let interval: TimeInterval = 0.5

    init(root: URL) {
        self.root = root
        self.codegen = Codegen(root: root)
    }

    func run() -> Int32 {
        log("watching \(root.path); press Control-C to stop")
        cycle(export: true)
        let schemaFile = [root.appendingPathComponent(Codegen.schemaPath)]
        let definitionFiles = [Codegen.xuiPath, Codegen.previewPath, Codegen.trackingPath].map {
            root.appendingPathComponent($0)
        }
        var dsl = fingerprint(dslFiles())
        var schema = fingerprint(schemaFile)
        var definitions = fingerprint(definitionFiles)
        while true {
            Thread.sleep(forTimeInterval: interval)
            let newDSL = fingerprint(dslFiles())
            let newSchema = fingerprint(schemaFile)
            let newDefinitions = fingerprint(definitionFiles)
            if newDSL != dsl || newSchema != schema {
                log(newSchema != schema ? "the schema changed" : "the x-ui DSL changed")
                cycle(export: true)
            } else if newDefinitions != definitions {
                log("the x-ui, preview or analytics file changed")
                cycle(export: false)
            } else {
                continue
            }
            // Take the fingerprints after the cycle, so its own writes do not trigger another.
            dsl = fingerprint(dslFiles())
            schema = fingerprint(schemaFile)
            definitions = fingerprint(definitionFiles)
        }
    }

    /// Generates, so the DSL compiles against the current schema; then, if
    /// asked, exports the DSL and generates the rules, screens and previews again.
    func cycle(export: Bool) {
        generate()
        guard export else { return }
        guard exportDSL() else {
            log("the export failed; fix the DSL and save again")
            return
        }
        generate()
    }

    func generate() {
        do {
            let written = try codegen.write()
            if written.isEmpty {
                log("the generated files are up to date")
            }
            for path in written {
                log("wrote \(path)")
            }
        } catch {
            log("error: \(error)")
        }
    }

    /// Builds and runs art2slop-xui in its own build directory, so it does
    /// not wait on the one this watcher was started from.
    func exportDSL() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "swift", "run", "--package-path", root.path,
            "--scratch-path", root.appendingPathComponent(".build/xui-export").path,
            "art2slop-xui", "--root", root.path,
        ]
        do {
            try process.run()
        } catch {
            log("cannot run swift: \(error)")
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// The DSL's hand-written Swift: everything in Sources/LibraryXUI except its Generated folder.
    func dslFiles() -> [URL] {
        let directory = root.appendingPathComponent("Sources/LibraryXUI")
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        var files: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            if url.deletingLastPathComponent().lastPathComponent != "Generated" {
                files.append(url)
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    /// Each file's modification date and size; a missing file counts too.
    func fingerprint(_ files: [URL]) -> [String: String] {
        var result: [String: String] = [:]
        for file in files {
            // A fresh URL each time: a URL caches the resource values it has read.
            let fresh = URL(fileURLWithPath: file.path)
            guard let values = try? fresh.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else {
                result[file.path] = "missing"
                continue
            }
            let date = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            result[file.path] = "\(date) \(values.fileSize ?? 0)"
        }
        return result
    }

    func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] art2slop-codegen: \(message)\n"
        FileHandle.standardOutput.write(Data(line.utf8))
    }
}
