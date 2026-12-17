import Foundation
import Observation

/// Trägt den MCP-Helfer bei Claude (Claude Code und die Claude-App) oder bei Codex ein, damit sie Projekte anlegen
/// und Videos zuordnen können. Geändert wird jeweils nur der Eintrag „lectern“.
@MainActor @Observable
final class Connections {
    enum Assistant: String { case claude = "Claude", codex = "Codex" }

    private(set) var connected: Set<Assistant> = []
    private(set) var busy: Assistant?
    var message: String?

    /// Der Helfer in dieser App; nil, wenn Lectern ohne App-Paket läuft, etwa beim Entwickeln.
    nonisolated static var helper: String? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/lectern-mcp")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url.path : nil
    }

    // HOME zuerst, damit sich das in einem Probelauf umlenken lässt.
    nonisolated private static var home: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory())
    }
    nonisolated private static var claudeCodeConfig: URL { home.appendingPathComponent(".claude.json") }
    nonisolated private static var claudeAppFolder: URL { home.appendingPathComponent("Library/Application Support/Claude") }
    nonisolated private static var claudeAppConfig: URL { claudeAppFolder.appendingPathComponent("claude_desktop_config.json") }
    nonisolated private static var codexConfig: URL { home.appendingPathComponent(".codex/config.toml") }

    /// Liest die Konfigurationen neu, etwa wenn die Projektliste erscheint.
    func refresh() {
        guard let helper = Self.helper else { return connected = [] }
        var result: Set<Assistant> = []
        if Self.command(in: Self.claudeCodeConfig) == helper || Self.command(in: Self.claudeAppConfig) == helper { result.insert(.claude) }
        if Self.codexHas(helper) { result.insert(.codex) }
        connected = result
    }

    func connect(_ assistant: Assistant) async {
        guard busy == nil else { return }
        guard let helper = Self.helper else {
            message = "Verbinden geht nur aus der installierten App, denn der Helfer liegt im App-Paket."
            return
        }
        busy = assistant
        message = await Task.detached { assistant == .claude ? Self.connectClaude(helper) : Self.connectCodex(helper) }.value
        busy = nil
        refresh()
    }

    // MARK: Claude

    nonisolated private static func connectClaude(_ helper: String) -> String {
        var done: [String] = []
        var problems: [String] = []
        if let claude = tool("claude") {
            if command(in: claudeCodeConfig) != helper {
                // Ein alter Eintrag, etwa von einer App an anderer Stelle, wird ersetzt.
                if command(in: claudeCodeConfig) != nil { _ = run(claude, ["mcp", "remove", "lectern", "-s", "user"]) }
                let result = run(claude, ["mcp", "add", "--scope", "user", "lectern", "--", helper])
                if !result.ok { problems.append("Claude Code meldet: \(result.output)") }
            }
            if command(in: claudeCodeConfig) == helper { done.append("Claude Code") }
        }
        if FileManager.default.fileExists(atPath: claudeAppFolder.path) {
            do {
                try addToClaudeApp(helper)
                done.append("der Claude-App")
            } catch {
                problems.append("Die Einstellungen der Claude-App ließen sich nicht ändern: \(error.localizedDescription)")
            }
        }
        if done.isEmpty && problems.isEmpty {
            return "Weder Claude Code noch die Claude-App ist auf diesem Mac zu finden. Nach der Installation hier noch einmal verbinden."
        }
        var text = done.isEmpty ? "" : "Verbunden mit " + done.joined(separator: " und ") + "."
        if done.contains("der Claude-App") { text += " Die Claude-App sieht Lectern nach dem nächsten Start." }
        if done.contains("Claude Code") { text += " Claude Code sieht Lectern in jeder neuen Sitzung." }
        return ([text] + problems).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Setzt in claude_desktop_config.json den Eintrag mcpServers.lectern; alles andere bleibt, wie es ist.
    nonisolated private static func addToClaudeApp(_ helper: String) throws {
        var json: [String: Any] = [:]
        if let data = try? Data(contentsOf: claudeAppConfig) {
            guard let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            json = existing
        }
        var servers = json["mcpServers"] as? [String: Any] ?? [:]
        servers["lectern"] = ["command": helper, "args": [String]()]
        json["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: claudeAppConfig, options: .atomic)
    }

    /// Der Befehl, der in einer JSON-Konfiguration unter mcpServers.lectern steht.
    nonisolated private static func command(in url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = json["mcpServers"] as? [String: Any],
              let lectern = servers["lectern"] as? [String: Any] else { return nil }
        return lectern["command"] as? String
    }

    // MARK: Codex

    nonisolated private static func connectCodex(_ helper: String) -> String {
        guard let codex = tool("codex") else {
            return "Codex ist auf diesem Mac nicht zu finden (Befehl codex). Nach der Installation hier noch einmal verbinden."
        }
        if !codexHas(helper) {
            if codexHas(nil) { _ = run(codex, ["mcp", "remove", "lectern"]) }
            let result = run(codex, ["mcp", "add", "lectern", "--", helper])
            if !result.ok { return "Codex meldet: \(result.output)" }
        }
        return codexHas(helper) ? "Verbunden mit Codex. Codex sieht Lectern in jeder neuen Sitzung."
            : "Codex hat den Eintrag nicht übernommen. Im Terminal: codex mcp add lectern -- \(helper)"
    }

    /// Ob config.toml einen Eintrag „lectern“ hat, mit diesem Helfer oder (nil) mit irgendeinem.
    nonisolated private static func codexHas(_ helper: String?) -> Bool {
        guard let toml = try? String(contentsOf: codexConfig, encoding: .utf8),
              let start = toml.range(of: "[mcp_servers.lectern]") else { return false }
        guard let helper else { return true }
        // Nur der eigene Abschnitt zählt, bis zur nächsten Überschrift.
        let rest = toml[start.upperBound...]
        let section = rest.range(of: "\n[").map { rest[..<$0.lowerBound] } ?? rest
        return section.contains(helper)
    }

    // MARK: Befehle

    /// Sucht ein Kommandozeilenwerkzeug. Apps aus dem Finder bekommen den PATH der Shell nicht mit; daher erst die
    /// üblichen Orte, dann die Login-Shell.
    nonisolated private static func tool(_ name: String) -> String? {
        let places = [".local/bin", ".claude/local", ".npm-global/bin"].map { home.appendingPathComponent($0).path }
            + ["/opt/homebrew/bin", "/usr/local/bin"]
        if let found = places.map({ "\($0)/\(name)" }).first(where: FileManager.default.isExecutableFile) { return found }
        let shell = run("/bin/zsh", ["-lic", "command -v \(name)"])
        return shell.output.split(separator: "\n").last.map(String.init).flatMap {
            $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil
        }
    }

    nonisolated private static func run(_ path: String, _ arguments: [String]) -> (ok: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        // Manche Werkzeuge sind Node-Skripte und brauchen node im PATH.
        environment["PATH"] = ([home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
            + [environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (false, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus == 0, output)
    }
}
