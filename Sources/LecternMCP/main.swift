import AVFoundation
import Foundation
import LecternCore

// Lectern als MCP-Server: JSON-RPC 2.0 über stdin und stdout, eine Nachricht pro Zeile. Der Helfer arbeitet nur auf
// den Projektordnern in Filme/Lectern; die App liest dieselben Dateien, sobald sie wieder im Vordergrund ist.
// Meldungen für Menschen gehen nach stderr, stdout gehört dem Protokoll.

struct Failure: Error { let message: String; init(_ message: String) { self.message = message } }

let instructions = """
Lectern ist ein Teleprompter für den Mac. Er zeigt ein Skript Satz für Satz, hört beim Sprechen mit und nimmt Kamera \
und Mikrofon auf. Zu jedem Satz kann ein Stück Video stumm mitlaufen, links neben der Kamera, damit man sieht, zu \
welchen Bildern man gerade spricht. Ablauf: create_project mit dem Sprechtext; die Antwort nummeriert die Zeilen \
(ein Satz pro Zeile). Dann set_video_segments mit den passenden Stellen aus dem Video der Präsentation. Danach öffnet \
die Person das Projekt in Lectern und spricht ein. Ohne Video funktioniert ein Projekt genauso, nur ohne Bilder.
"""

let tools: [[String: Any]] = [
    [
        "name": "list_projects",
        "description": "Alle Lectern-Projekte: Name, Ordner, Zahl der Zeilen, wie viele aufgenommen sind, ob es Videosegmente gibt.",
        "inputSchema": ["type": "object", "properties": [String: Any]()],
    ],
    [
        "name": "create_project",
        "description": """
        Legt ein Lectern-Projekt mit einem Sprechtext an und gibt die Zeilen nummeriert zurück. Format: Absätze durch \
        Leerzeilen getrennt; jeder Satz wird eine Zeile. Eine Zeile wie „# Anna, nach Szene 1“ ist eine \
        Überschrift: der Teil vor dem Komma ist die Person, die spricht, der Rest der Name des Abschnitts; sie wird \
        nicht vorgelesen. Gibt es den Namen schon, bekommt der Ordner eine Nummer angehängt.
        """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "name": ["type": "string", "description": "Name des Projekts, wird der Ordnername in Filme/Lectern"],
                "script": ["type": "string", "description": "Der ganze Sprechtext"],
            ],
            "required": ["name", "script"],
        ],
    ],
    [
        "name": "get_project",
        "description": "Zeilen eines Projekts mit Nummer, Person, Abschnitt, Text, ob aufgenommen und welches Videosegment dazu läuft; dazu die Videosegmente und der Pfad des fertigen Videos.",
        "inputSchema": [
            "type": "object",
            "properties": ["project": ["type": "string", "description": "Name des Projekts wie in list_projects"]],
            "required": ["project"],
        ],
    ],
    [
        "name": "set_video_segments",
        "description": """
        Legt fest, welches Stück Video bei welchen Zeilen stumm mitläuft, und ersetzt alle bisherigen Segmente des \
        Projekts (eine leere Liste entfernt alle). Lectern kopiert jeden Zeitbereich ohne Neukodieren in den Ordner \
        Videos des Projekts; die Quelle wird danach nicht mehr gebraucht. Ein Segment gilt für die Zeilen from_line \
        bis to_line. Ohne line_starts bekommt jede Zeile so viel Zeit, wie ihr Anteil an den Wörtern ist. Wer weiß, \
        wann im Video welcher Satz dran ist, gibt line_starts an: eine Startzeit pro Zeile in Sekunden der Quelle, \
        aufsteigend, die erste gleich start. Beim Einsprechen läuft das Video ab dem Beginn des Satzes und hält an \
        seinem Ende an, bis der nächste Satz dran ist. Segmente dürfen sich in den Zeilen nicht überschneiden. \
        Quellen muss macOS lesen können (mov, mp4, m4v); andere Formate vorher umwandeln.
        """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "project": ["type": "string"],
                "segments": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "from_line": ["type": "integer", "description": "Erste Zeile, wie create_project oder get_project sie nummeriert (ab 1)"],
                            "to_line": ["type": "integer", "description": "Letzte Zeile, einschließlich"],
                            "source": ["type": "string", "description": "Absoluter Pfad der Videodatei"],
                            "start": ["type": "number", "description": "Beginn in der Quelle, Sekunden"],
                            "end": ["type": "number", "description": "Ende in der Quelle, Sekunden"],
                            "line_starts": ["type": "array", "items": ["type": "number"], "description": "Optional: Beginn jeder Zeile in der Quelle, Sekunden"],
                        ],
                        "required": ["from_line", "to_line", "source", "start", "end"],
                    ],
                ],
            ],
            "required": ["project", "segments"],
        ],
    ],
]

// MARK: Werkzeuge

func folder(_ name: Any?) throws -> URL {
    guard let name = name as? String, !name.isEmpty else { throw Failure("project fehlt.") }
    guard let match = Projects.folders().first(where: { $0.lastPathComponent == name }) else {
        let names = Projects.folders().map(\.lastPathComponent).sorted().joined(separator: ", ")
        throw Failure("Kein Projekt „\(name)“. Vorhanden: \(names.isEmpty ? "keine" : names).")
    }
    return match
}

func lines(_ cues: [Cue]) -> [[String: Any]] {
    cues.enumerated().map { ["line": $0.offset + 1, "speaker": $0.element.speaker, "section": $0.element.section, "text": $0.element.text] }
}

func listProjects() throws -> Any {
    Projects.folders().sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { project -> [String: Any]? in
        guard let file = Projects.read(project), let cues = try? Projects.cues(project, file) else { return nil }
        return ["project": project.lastPathComponent, "folder": project.path, "lines": cues.count,
                "recorded": file.takes.count, "video_segments": Projects.videos(project).count]
    }
}

func createProject(_ args: [String: Any]) throws -> Any {
    guard let name = args["name"] as? String, let script = args["script"] as? String else { throw Failure("name und script fehlen.") }
    try FileManager.default.createDirectory(at: Projects.folder, withIntermediateDirectories: true)
    let project = try Projects.create(name: name, text: script, ext: "md", source: "")
    let cues = try Projects.cues(project, Projects.read(project)!)
    return ["project": project.lastPathComponent, "folder": project.path, "lines": lines(cues)]
}

func getProject(_ args: [String: Any]) throws -> Any {
    let project = try folder(args["project"])
    guard let file = Projects.read(project) else { throw Failure("Projekt.json fehlt oder ist beschädigt.") }
    let cues = try Projects.cues(project, file)
    let segments = Projects.videos(project)
    var rows = lines(cues)
    for i in rows.indices {
        rows[i]["recorded"] = file.takes[String(i)] != nil
        if let segment = segments.first(where: { ($0.first...$0.last).contains(i) }) {
            rows[i]["video"] = segment.file
        }
    }
    let videos = ((try? FileManager.default.contentsOfDirectory(at: project, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "mov" }.map(\.path)
    return ["project": project.lastPathComponent, "folder": project.path, "person": file.person as Any,
            "finished_videos": videos, "lines": rows,
            "video_segments": segments.map { ["file": $0.file, "from_line": $0.first + 1, "to_line": $0.last + 1,
                                              "source": $0.source, "start": $0.sourceRange.lowerBound,
                                              "end": $0.sourceRange.upperBound, "duration": $0.duration] }]
}

func setVideoSegments(_ args: [String: Any]) async throws -> Any {
    let project = try folder(args["project"])
    guard let file = Projects.read(project) else { throw Failure("Projekt.json fehlt oder ist beschädigt.") }
    let count = try Projects.cues(project, file).count
    guard let items = args["segments"] as? [[String: Any]] else { throw Failure("segments muss eine Liste sein.") }

    // Erst alles prüfen, dann kopieren: Ein Fehler in Segment 5 soll nicht die Hälfte geschrieben hinterlassen.
    struct Plan { let first: Int; let last: Int; let source: URL; let range: ClosedRange<Double>; let starts: [Double]? }
    var plans: [Plan] = []
    for (n, item) in items.enumerated() {
        let label = "Segment \(n + 1)"
        guard let from = (item["from_line"] as? NSNumber)?.intValue, let to = (item["to_line"] as? NSNumber)?.intValue,
              let path = item["source"] as? String, let start = (item["start"] as? NSNumber)?.doubleValue,
              let end = (item["end"] as? NSNumber)?.doubleValue else {
            throw Failure("\(label): from_line, to_line, source, start und end sind nötig.")
        }
        guard 1 <= from, from <= to, to <= count else { throw Failure("\(label): Zeilen \(from) bis \(to) passen nicht; das Skript hat \(count) Zeilen.") }
        guard start >= 0, end > start + 0.1 else { throw Failure("\(label): end muss nach start liegen.") }
        guard path.hasPrefix("/"), FileManager.default.isReadableFile(atPath: path) else { throw Failure("\(label): \(path) ist kein lesbarer absoluter Pfad.") }
        var starts: [Double]?
        if let marks = item["line_starts"] as? [NSNumber] {
            let values = marks.map(\.doubleValue)
            guard values.count == to - from + 1, values == values.sorted(), values.allSatisfy({ (start...end).contains($0) }) else {
                throw Failure("\(label): line_starts braucht \(to - from + 1) aufsteigende Zeiten zwischen start und end.")
            }
            starts = values.map { $0 - start }
        }
        if let clash = plans.first(where: { $0.first <= to - 1 && from - 1 <= $0.last }) {
            throw Failure("\(label): Zeilen \(from) bis \(to) überschneiden sich mit Zeilen \(clash.first + 1) bis \(clash.last + 1).")
        }
        plans.append(Plan(first: from - 1, last: to - 1, source: URL(fileURLWithPath: path), range: start...end, starts: starts))
    }

    let videos = project.appendingPathComponent("Videos")
    try FileManager.default.createDirectory(at: videos, withIntermediateDirectories: true)
    let old = Projects.videos(project)
    var segments: [VideoSegment] = []
    for plan in plans.sorted(by: { $0.first < $1.first }) {
        // Der Name sagt, woher das Stück kommt; gleiche Angaben ergeben dieselbe Datei, die dann nicht neu entsteht.
        let name = String(format: "Zeilen %d-%d, %@ %.1f-%.1f.mov", plan.first + 1, plan.last + 1,
                          plan.source.deletingPathExtension().lastPathComponent, plan.range.lowerBound, plan.range.upperBound)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let target = videos.appendingPathComponent(name)
        let duration: Double
        if let known = old.first(where: { $0.file == name }), FileManager.default.fileExists(atPath: target.path) {
            duration = known.duration
        } else {
            duration = try await cut(plan.source, plan.range, into: target)
        }
        segments.append(VideoSegment(file: name, first: plan.first, last: plan.last, duration: duration,
                                     starts: plan.starts?.map { min($0, duration) }, source: plan.source.path,
                                     sourceRange: plan.range))
    }
    try Projects.writeVideos(segments, to: project)
    // Stücke, die keine Zeile mehr braucht, fallen weg; die App liest nur, was in Videos.json steht.
    let keep = Set(segments.map(\.file))
    for url in (try? FileManager.default.contentsOfDirectory(at: videos, includingPropertiesForKeys: nil)) ?? []
    where !keep.contains(url.lastPathComponent) {
        try? FileManager.default.removeItem(at: url)
    }
    return ["project": project.lastPathComponent, "video_segments": segments.count,
            "note": "Lectern zeigt die Segmente, sobald das Projekt geöffnet ist oder die App wieder in den Vordergrund kommt.",
            "files": segments.map { ["file": $0.file, "from_line": $0.first + 1, "to_line": $0.last + 1, "duration": $0.duration] }]
}

/// Kopiert einen Zeitbereich der Videospur ohne Neukodieren und ohne Ton. Gibt die Länge zurück.
func cut(_ source: URL, _ range: ClosedRange<Double>, into target: URL) async throws -> Double {
    let asset = AVURLAsset(url: source)
    guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
        throw Failure("\(source.lastPathComponent) hat keine Videospur, die macOS lesen kann. Vorher in mp4 oder mov umwandeln.")
    }
    let available = try await track.load(.timeRange)
    let wanted = CMTimeRange(start: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                             end: CMTime(seconds: range.upperBound, preferredTimescale: 600)).intersection(available)
    guard wanted.duration.seconds > 0.1 else {
        throw Failure("\(source.lastPathComponent): \(range.lowerBound) bis \(range.upperBound) s liegt außerhalb des Videos (Länge \(Int(available.end.seconds)) s).")
    }
    let composition = AVMutableComposition()
    guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
        throw Failure("Videospur konnte nicht angelegt werden.")
    }
    try video.insertTimeRange(wanted, of: track, at: .zero)
    video.preferredTransform = try await track.load(.preferredTransform)
    guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
        throw Failure("Export ist für \(source.lastPathComponent) nicht möglich.")
    }
    let temporary = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mov")
    defer { try? FileManager.default.removeItem(at: temporary) }
    try await export.export(to: temporary, as: .mov)
    try? FileManager.default.removeItem(at: target)
    try FileManager.default.moveItem(at: temporary, to: target)
    return wanted.duration.seconds
}

// MARK: Protokoll

func send(_ message: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

func text(_ value: Any) -> String {
    guard JSONSerialization.isValidJSONObject(value),
          let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    else { return "\(value)" }
    return String(decoding: data, as: UTF8.self)
}

func call(_ name: String, _ args: [String: Any]) async -> [String: Any] {
    do {
        let result: Any
        switch name {
        case "list_projects": result = try listProjects()
        case "create_project": result = try createProject(args)
        case "get_project": result = try getProject(args)
        case "set_video_segments": result = try await setVideoSegments(args)
        default: throw Failure("Unbekanntes Werkzeug \(name).")
        }
        return ["content": [["type": "text", "text": text(result)]], "isError": false]
    } catch {
        let message = (error as? Failure)?.message ?? error.localizedDescription
        return ["content": [["type": "text", "text": message]], "isError": true]
    }
}

while let line = readLine(strippingNewline: true) {
    guard let data = line.data(using: .utf8), let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let method = message["method"] as? String else { continue }
    // Ohne id ist es eine Benachrichtigung, etwa notifications/initialized; darauf kommt keine Antwort.
    guard let id = message["id"] else { continue }
    let params = message["params"] as? [String: Any] ?? [:]
    switch method {
    case "initialize":
        send(["jsonrpc": "2.0", "id": id, "result": [
            "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
            "capabilities": ["tools": [String: Any]()],
            "serverInfo": ["name": "lectern", "version": "1.0.0"],
            "instructions": instructions,
        ]])
    case "ping":
        send(["jsonrpc": "2.0", "id": id, "result": [String: Any]()])
    case "tools/list":
        send(["jsonrpc": "2.0", "id": id, "result": ["tools": tools]])
    case "tools/call":
        let result = await call(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:])
        send(["jsonrpc": "2.0", "id": id, "result": result])
    default:
        send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unbekannte Methode \(method)"]])
    }
}
