import Foundation

/// Hermes loads opt-in plugins from its profile. Its own CLI handles config edits.
enum HermesConnection {
    private static let name = "burrow-notifications"
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static var cli: URL? {
        [home.appendingPathComponent(".local/bin/hermes"),
         URL(fileURLWithPath: "/Applications/Hermes Agent.app/Contents/Resources/agent-payload/bin/hermes"),
         URL(fileURLWithPath: "/opt/homebrew/bin/hermes"),
         URL(fileURLWithPath: "/usr/local/bin/hermes")]
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var available: Bool { cli != nil }

    private static var directory: URL {
        let profile = ProcessInfo.processInfo.environment["HERMES_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".hermes")
        return profile.appendingPathComponent("plugins").appendingPathComponent(name)
    }

    private static func run(_ args: [String]) -> Data? {
        guard let cli else { return nil }
        let proc = Process(), output = Pipe()
        proc.executableURL = cli
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.standardOutput = output
        do {
            try proc.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return proc.terminationStatus == 0 ? data : nil
        } catch { return nil }
    }

    static func isConnected() -> Bool {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("__init__.py").path),
              let data = run(["plugins", "list", "--user", "--enabled", "--json"]),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return false }
        return entries.contains { $0["name"] as? String == name && $0["status"] as? String == "enabled" }
    }

    private static var desktopDirectory: URL {
        directory.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("desktop-plugins").appendingPathComponent(name)
    }

    private static func installDesktopFiles(from source: URL) throws {
        let fm = FileManager.default
        let dashboard = directory.appendingPathComponent("dashboard")
        for (folder, path) in [(dashboard, "dashboard/manifest.json"), (dashboard, "dashboard/plugin_api.py"),
                               (desktopDirectory, "plugin.js")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let contents = try Data(contentsOf: source.appendingPathComponent(path))
            let target = folder.appendingPathComponent((path as NSString).lastPathComponent)
            if (try? Data(contentsOf: target)) != contents { try contents.write(to: target, options: .atomic) }
        }
    }

    static func upgradeDesktopFilesIfConnected() {
        guard let source = Bundle.appModule.url(forResource: name, withExtension: nil, subdirectory: "Resources"),
              FileManager.default.fileExists(atPath: directory.appendingPathComponent("__init__.py").path),
              isConnected() else { return }
        try? installDesktopFiles(from: source)
    }

    static func setEnabled(_ enabled: Bool) -> Bool {
        let fm = FileManager.default
        guard enabled else {
            guard !fm.fileExists(atPath: directory.path) || run(["plugins", "disable", name]) != nil else { return false }
            let ui = desktopDirectory.appendingPathComponent("plugin.js")
            if fm.fileExists(atPath: ui.path) { return (try? fm.removeItem(at: ui)) != nil }
            return true
        }
        guard available, let source = Bundle.appModule.url(forResource: name, withExtension: nil, subdirectory: "Resources") else { return false }
        do {
            // Link individual files so that Python's __pycache__ belongs to the
            // profile and app updates automatically supply the current hooks.
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            for file in ["__init__.py", "plugin.yaml"] {
                let link = directory.appendingPathComponent(file)
                let target = source.appendingPathComponent(file)
                if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == target.path { continue }
                try fm.createSymbolicLink(at: link, withDestinationURL: target)
            }
            try installDesktopFiles(from: source)
            return run(["plugins", "enable", name, "--no-allow-tool-override"]) != nil
        } catch { return false }
    }
}
