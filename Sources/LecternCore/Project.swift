import Foundation

/// Der gültige Versuch einer Zeile: welche Rohdatei und welcher Zeitbereich darin.
public struct Take: Equatable, Codable, Sendable {
    public var source: Int
    public var range: ClosedRange<Double>

    public init(source: Int, range: ClosedRange<Double>) {
        self.source = source
        self.range = range
    }
}

/// Was in Projekt.json steht.
public struct ProjectFile: Codable, Equatable, Sendable {
    /// Woher das Skript kam. Wird es noch einmal geöffnet, geht dieses Projekt auf. Leer bei Projekten, die über
    /// MCP angelegt wurden.
    public var source: String
    /// Die Skriptkopie im Projektordner.
    public var script: String
    public var person: String?
    /// Die Zeile im ganzen Skript, bei der man zuletzt war.
    public var line = 0
    /// Rohdateien im Ordner Rohaufnahmen.
    public var raw: [String] = []
    /// Pro Zeile im ganzen Skript (als Text, damit JSON ein Objekt schreibt) der gültige Versuch.
    public var takes: [String: Take] = [:]
    /// Wie oft welche Lautstärke gemessen wurde, Schlüssel in Viertel-dBFS. Fehlt in Projekten, die vor der
    /// Lautstärkeanzeige angelegt wurden; daher optional.
    public var loudness: [String: Int]?

    public init(source: String, script: String) {
        self.source = source
        self.script = script
    }
}

/// Ein Stück Video, das stumm läuft, während bestimmte Zeilen gesprochen werden. Die Datei liegt im Ordner Videos
/// des Projekts; welche Stücke es gibt, steht in Videos.json. Beides schreibt nur der MCP-Helfer, die App liest es.
public struct VideoSegment: Codable, Equatable, Sendable {
    /// Datei im Ordner Videos.
    public var file: String
    /// Erste und letzte Zeile im ganzen Skript, ab 0 gezählt.
    public var first: Int
    public var last: Int
    /// Länge der Datei in Sekunden.
    public var duration: Double
    /// Wo in der Datei jede Zeile beginnt, eine Zahl pro Zeile, aufsteigend. nil: nach Wortzahl aufgeteilt.
    public var starts: [Double]?
    /// Woher das Stück stammt: Quelldatei und Zeitbereich darin.
    public var source: String
    public var sourceRange: ClosedRange<Double>

    public init(file: String, first: Int, last: Int, duration: Double, starts: [Double]?, source: String,
                sourceRange: ClosedRange<Double>) {
        self.file = file
        self.first = first
        self.last = last
        self.duration = duration
        self.starts = starts
        self.source = source
        self.sourceRange = sourceRange
    }

    /// Der Bereich jeder Zeile in der Datei. `words`: Wortzahl jeder Zeile von `first` bis `last`. Ohne `starts`
    /// bekommt jede Zeile so viel Zeit, wie ihr Anteil an den Wörtern ist; genau ist das nicht, es zeigt nur
    /// ungefähr, welches Bild zu welchem Satz gehört.
    public func ranges(words: [Int]) -> [ClosedRange<Double>] {
        let count = last - first + 1
        var begins: [Double]
        if let starts, starts.count == count {
            begins = starts.map { min(max(0, $0), duration) }
        } else {
            let weights = (0..<count).map { Double(max(1, words.indices.contains($0) ? words[$0] : 1)) }
            let total = weights.reduce(0, +)
            var sum = 0.0
            begins = weights.map { weight in
                defer { sum += weight }
                return duration * sum / total
            }
        }
        return begins.indices.map { i in
            begins[i]...max(begins[i], i + 1 < begins.count ? begins[i + 1] : duration)
        }
    }
}

public enum ScriptError: LocalizedError {
    case empty
    public var errorDescription: String? { "Die Datei enthält keinen Text, der vorgelesen werden kann." }
}

/// Die Projektordner. Jedes Projekt ist ein Ordner mit Projekt.json, der Skriptkopie, dem Ordner Rohaufnahmen und,
/// wenn es welche gibt, Videos.json und dem Ordner Videos.
public enum Projects {
    /// Filme/Lectern. Die Umgebungsvariable LECTERN_PROJECTS legt einen anderen Ort fest, für Probeläufe.
    public static var folder: URL = ProcessInfo.processInfo.environment["LECTERN_PROJECTS"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Lectern")

    public static func folders() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Projekt.json").path) }
    }

    public static func read(_ project: URL) -> ProjectFile? {
        guard let data = try? Data(contentsOf: project.appendingPathComponent("Projekt.json")) else { return nil }
        return try? JSONDecoder().decode(ProjectFile.self, from: data)
    }

    public static func write(_ file: ProjectFile, to project: URL) throws {
        try encode(file).write(to: project.appendingPathComponent("Projekt.json"), options: .atomic)
    }

    public static func videos(_ project: URL) -> [VideoSegment] {
        guard let data = try? Data(contentsOf: project.appendingPathComponent("Videos.json")) else { return [] }
        return (try? JSONDecoder().decode([VideoSegment].self, from: data)) ?? []
    }

    public static func writeVideos(_ segments: [VideoSegment], to project: URL) throws {
        try encode(segments).write(to: project.appendingPathComponent("Videos.json"), options: .atomic)
    }

    /// Legt ein Projekt an: einen Ordner mit dem Namen (gibt es ihn schon, mit angehängter Nummer), darin die
    /// Skriptkopie und Projekt.json. `ext`: Endung der Skriptkopie, txt oder md.
    public static func create(name: String, text: String, ext: String, source: String) throws -> URL {
        guard !ScriptParser.parse(text).isEmpty else { throw ScriptError.empty }
        // Schrägstrich und Doppelpunkt sind in Ordnernamen nicht erlaubt.
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = clean.isEmpty || clean.hasPrefix(".") ? "Projekt" : clean
        var project = folder.appendingPathComponent(base)
        var n = 2
        while FileManager.default.fileExists(atPath: project.path) {
            project = folder.appendingPathComponent("\(base) \(n)")
            n += 1
        }
        try FileManager.default.createDirectory(at: project.appendingPathComponent("Rohaufnahmen"), withIntermediateDirectories: true)
        let script = "Skript." + (ext.isEmpty ? "txt" : ext)
        try text.write(to: project.appendingPathComponent(script), atomically: true, encoding: .utf8)
        try write(ProjectFile(source: source, script: script), to: project)
        return project
    }

    /// Die Zeilen des Projekts, so wie Lectern sie anzeigt.
    public static func cues(_ project: URL, _ file: ProjectFile) throws -> [Cue] {
        ScriptParser.parse(try String(contentsOf: project.appendingPathComponent(file.script), encoding: .utf8))
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }
}
