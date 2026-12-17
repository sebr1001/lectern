import AppKit
import AVFoundation
import Observation
import LecternCore
import UniformTypeIdentifiers

@MainActor @Observable
final class PrompterModel {
    /// `paused`: Die Aufnahme ist angehalten, nichts ist gespeichert. Fortsetzen nimmt ins selbe Video weiter auf.
    enum Mode { case idle, following, recording, paused }
    /// Was neu aufgenommen wird, wenn der gewählte Satz schon eine Aufnahme hat.
    enum Redo { case sentence, section, rest }

    /// Der Ordner des offenen Projekts. Ein Projekt gehört zu einem Skript, siehe `open(_:)`.
    private(set) var projectFolder: URL?
    private var project: ProjectFile?
    /// Alle Projekte in Filme/Lectern, das zuletzt geänderte zuerst.
    private(set) var projects: [ProjectSummary] = []
    private var allCues: [Cue] = []
    /// Zu jeder angezeigten Zeile ihre Nummer im ganzen Skript.
    private var lineIDs: [Int] = []
    /// Die Zeilen, die angezeigt werden: alle oder nur die der gewählten Person.
    private(set) var cues: [Cue] = []
    private(set) var speakers: [String] = []
    private(set) var index = 0 { didSet { if index != oldValue { syncVideo() } } }
    /// Wörter der aktuellen Zeile, die schon gesagt wurden.
    private(set) var spoken: Set<Int> = []
    private(set) var mode = Mode.idle { didSet { if mode != oldValue { syncVideo() } } }
    private(set) var recordingStart: Date?
    private(set) var saving = false
    /// Die Rohdatei wird gerade abgeschlossen, zum Beispiel nach einer Pause.
    private(set) var finishing = false
    /// Wie lange bis zur letzten Pause aufgenommen wurde.
    private(set) var recorded: TimeInterval = 0
    private(set) var lastVideo: URL?
    var status: String?

    /// Nur die Sätze dieser Person. Gehört zum Projekt.
    var person: String? {
        didSet { applyFilter() }
    }
    var cameraID = UserDefaults.standard.string(forKey: "cameraID") {
        didSet { UserDefaults.standard.set(cameraID, forKey: "cameraID"); applyDevices() }
    }
    var microphoneID = UserDefaults.standard.string(forKey: "microphoneID") {
        didSet { UserDefaults.standard.set(microphoneID, forKey: "microphoneID"); applyDevices() }
    }
    var background = Background(rawValue: UserDefaults.standard.string(forKey: "background") ?? "") ?? .original {
        didSet {
            UserDefaults.standard.set(background.rawValue, forKey: "background")
            recorder.setBackground(background)
        }
    }

    /// Ob die Tonhöhe an einer Männer- oder Frauenstimme gemessen wird.
    var voiceRange = VoiceRange(rawValue: UserDefaults.standard.string(forKey: "voiceRange") ?? "") ?? .male {
        didSet { UserDefaults.standard.set(voiceRange.rawValue, forKey: "voiceRange") }
    }
    /// Tonhöhe (Hz, Median der letzten Sekunden) und Sprechtempo (Wörter pro Minute, letzte 15 s), solange
    /// mitgehört wird. nil, solange es zu wenig Gesprochenes dafür gibt.
    private(set) var pitch: Double?
    private(set) var wordsPerMinute: Double?
    /// Wie oft welcher Wert seit dem Start gemessen wurde, für die Heatmap an den Skalen. Tonhöhe in Hz alle
    /// 0,5 s, Tempo in Wörtern pro Minute jede Sekunde, solange gesprochen wird.
    private(set) var pitchCounts: [Int: Int] = [:]
    /// Ob Tonhöhe und Tempo unter (-1), im (0) oder über (1) dem Ziel liegen. Wechselt erst nach drei Meldungen
    /// in Folge (Tonhöhe 1,5 s, Tempo 3 s), damit der Hinweis an der Grenze nicht flackert.
    private(set) var pitchSide = Settled(0, needed: 3)
    private(set) var tempoSide = Settled(0, needed: 3)
    private(set) var tempoCounts: [Int: Int] = [:]
    /// Lautstärke in dBFS, solange mitgehört wird, und wie oft welcher Wert (in Viertel-dB) gemessen wurde, über das
    /// ganze Projekt. Daraus ergeben sich Mitte und Ziel der Skala, damit ein Satz, der Tage später neu aufgenommen
    /// wird, so laut ist wie die anderen.
    private(set) var loudness: Double?
    private(set) var loudnessCounts: [Int: Int] = [:]
    private(set) var loudnessSide = Settled(0, needed: 3)
    var loudnessTarget: ClosedRange<Double>? { Voice.loudnessTarget(loudnessCounts) }
    /// Mitte der Lautstärkeskala: die übliche Lautstärke im Projekt; vor der ersten Messung der Wert, mit dem man beginnt.
    var loudnessCenter: Double? { Voice.median(of: loudnessCounts, step: Voice.loudnessStep) ?? loudness }

    let recorder = Recorder()
    private let meter = VoiceMeter()
    /// Wann die Erkennung wie viele Wörter insgesamt geliefert hatte; `taskWords` zählt in der laufenden Erkennung.
    private var wordEvents: [(time: Double, words: Int)] = []
    private var lastTempoUpdate = 0.0
    private var taskWords = 0
    private var follower: SpeechFollower?
    private var progress = Matcher.Progress()
    /// Alles, was seit dem letzten Neustart der Erkennung gesagt wurde, und wo darin die aktuelle Zeile beginnt.
    private var heardWords: [SpeechFollower.Word] = []
    private var lineStart = 0
    /// Wann jedes gehörte Wort zuerst ankam, in Sekunden der Aufnahme. Solange die Erkennung keine Zeiten nennt,
    /// lässt sich daraus schätzen, wann es gesagt wurde.
    private var arrivals: [Double] = []
    /// Die Zeile davor. Wer sie gleich noch einmal von vorn liest, nimmt sie neu auf.
    private var repeatable: Int?
    /// Diese Zeile wurde von vorn begonnen; ihr Versuch fängt beim neuen Anlauf an.
    private var restartedLine: Int?
    /// Ein solcher Versuch, dessen Schnitt nachgebessert wird, sobald die Erkennung die genauen Zeiten liefert.
    private var refine: (line: Int, take: Take)?
    private var lastHeard = Date()
    /// Eine Aufnahme besteht aus Rohdateien und pro Zeile dem letzten gültigen Versuch darin. Das fertige Video
    /// setzt die Versuche in Skriptreihenfolge zusammen. Zeilen, die am Stück gelesen wurden, liegen direkt
    /// hintereinander in derselben Rohdatei; dort entsteht kein Schnitt.
    /// Pro Zeile im ganzen Skript der gültige Versuch. So bleiben Aufnahmen erhalten, wenn man die Person wechselt.
    private var scriptTakes: [Int: Take] = [:]
    /// Rohdateien im Projektordner; `Take.source` zählt hier hinein. Sie bleiben, auch wenn kein Satz sie mehr
    /// braucht. Nur Abbrechen löscht die Dateien der verworfenen Aufnahme; der Eintrag bleibt, damit die Nummern stimmen.
    private var sources: [URL] = []
    /// Bei Neu aufnehmen: die Sätze, die der Reihe nach drankommen. Danach wird von selbst gespeichert.
    private var plan: ClosedRange<Int>?
    /// Ab dieser Rohdatei stammt alles aus der laufenden Aufnahme; Abbrechen löscht diese Dateien.
    private var firstNewSource = 0
    /// Der laufende Versuch: welche Zeile, ab wann in der aktuellen Rohdatei, und ob die Stille davor wegfallen soll.
    private var attempt: (line: Int, start: Double, trim: Bool)?
    /// Nach einem Satz, der zwischendurch neu aufgenommen wird, geht es hier weiter.
    private var resumeAt: Int?
    /// Die Versuche beim Start der Aufnahme. Abbrechen kehrt zu ihnen zurück.
    private var snapshot: [Int: Take]?
    /// Bei dieser Zeile begann die Aufnahme. Abbrechen springt dorthin zurück.
    private var sessionStart = 0
    private var timer: Timer?
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    /// Wie weit seit dem letzten Zeilenschritt gescrollt wurde.
    private var scrolled = 0.0
    /// Beim Scrollen: welche Zeile oben steht und bei welcher aktuellen Zeile gescrollt wurde. Springt die aktuelle
    /// Zeile weiter oder geht das Lesen weiter, steht wieder sie oben.
    private var browse: (from: Int, top: Int)?
    /// Die Zeile, die durch Scrollen oben steht; nil, wenn die aktuelle oben steht.
    var browseTop: Int? {
        guard let browse, browse.from == index, cues.indices.contains(browse.top) else { return nil }
        return browse.top
    }

    var current: Cue? { cues.indices.contains(index) ? cues[index] : nil }
    /// Der Versuch einer angezeigten Zeile, falls sie aufgenommen ist.
    func take(_ line: Int) -> Take? { lineIDs.indices.contains(line) ? scriptTakes[lineIDs[line]] : nil }
    /// Das Video des Projekts, für alle Personen oder nur für die gewählte.
    private var videoURL: URL? {
        projectFolder.map { $0.appendingPathComponent($0.lastPathComponent + (person.map { " (\($0))" } ?? "") + ".mov") }
    }
    /// Der Abschnitt des gewählten Satzes, wenn er mehr als diesen einen Satz und weniger als das ganze Skript umfasst.
    var section: Range<Int>? {
        guard let block = blocks(cues).first(where: { $0.contains(index) }), block.count > 1, block.count < cues.count else { return nil }
        return block
    }
    /// Ob gerade mitgelesen wird, mit oder ohne Aufnahme.
    var isRunning: Bool { mode == .following || mode == .recording }
    /// Ob eine Aufnahme läuft oder angehalten ist.
    var isRecordingSession: Bool { mode == .recording || mode == .paused }
    var next: Cue? { upcomingIndex.map { cues[$0] } }

    /// Die Zeile, die nach der aktuellen kommt. In der Aufnahme ist das die nächste, die noch fehlt, also nach
    /// einem neu aufgenommenen Satz die, bei der man vorher war.
    var upcomingIndex: Int? {
        guard isRecordingSession else { return index + 1 < cues.count ? index + 1 : nil }
        let from = resumeAt ?? index + 1
        if let plan { return plan.contains(from) && from != index ? from : nil }
        return cues.indices.first { $0 >= from && $0 != index && take($0) == nil }
    }

    /// Die aktuelle Zeile und die drei, die danach drankommen. Zu sehen sind die ersten drei; die vierte liegt
    /// unsichtbar darunter, damit sie beim Weiterblättern im selben Zug nachrückt wie die anderen.
    var shownIndices: [Int] {
        guard cues.indices.contains(index) else { return [] }
        guard let second = upcomingIndex else { return [index] }
        var result = [index, second]
        while result.count < 4, let last = result.last, let next = line(after: last, shown: result) {
            result.append(next)
        }
        return result
    }

    /// Welcher Satz nach `last` angezeigt wird: der nächste im Skript, in der Aufnahme der nächste, der noch fehlt,
    /// bei Neu aufnehmen der nächste des Bereichs.
    private func line(after last: Int, shown: [Int]) -> Int? {
        guard isRecordingSession else { return last + 1 < cues.count ? last + 1 : nil }
        if let plan { return plan.contains(last + 1) ? last + 1 : nil }
        return cues.indices.first { $0 > last && !shown.contains($0) && take($0) == nil }
    }

    init() {
        meter.onPitch = { [weak self] hz in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.isRunning else { return }
                // Kleine Schwankungen unter 4 Hz ändern die Anzeige nicht; in Sprechpausen bleibt der letzte Wert.
                let shown = Voice.steady(hz, shown: self.pitch, threshold: 4)
                if shown != self.pitch { self.pitch = shown }
                if let shown { self.pitchSide.update(Voice.side(of: shown, in: self.voiceRange.range)) }
                if let hz { self.pitchCounts[Int(hz.rounded()), default: 0] += 1 }
            }
        }
        meter.onLevel = { [weak self] db in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                let shown = Voice.steady(db, shown: self.loudness, threshold: 1)
                if shown != self.loudness { self.loudness = shown }
                if let db { self.loudnessCounts[Int((db / Voice.loudnessStep).rounded()), default: 0] += 1 }
                if let shown, let target = self.loudnessTarget { self.loudnessSide.update(Voice.side(of: shown, in: target)) }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            // Fertige Sätze sind schon gespeichert; hier kommt nur noch die Stelle dazu, an der man war.
            MainActor.assumeIsolated { self?.save() }
        }
        recorder.onError = { [weak self] message in self?.status = message }
        recorder.setBackground(background)
        // Der MCP-Helfer legt Projekte an und ändert Videosegmente, während Lectern im Hintergrund ist.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshProjects()
                self.reloadVideos()
                self.connections.refresh()
            }
        }
        rescueLeftovers()
        refreshProjects()
    }

    // MARK: Projekte

    /// Öffnet ein Skript. Gibt es dafür schon ein Projekt, geht dieses auf, sonst wird eines angelegt: ein Ordner in
    /// Filme/Lectern mit einer Kopie des Skripts, Projekt.json, den Rohaufnahmen und den fertigen Videos.
    func load(_ url: URL) throws {
        guard mode == .idle, !saving else { return }
        // Die Skriptkopie in einem Projektordner öffnet dieses Projekt.
        if Projects.read(url.deletingLastPathComponent()) != nil { return try open(url.deletingLastPathComponent()) }
        if let existing = Projects.folders().first(where: { Projects.read($0)?.source == url.path }) {
            return try open(existing)
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        try open(Projects.create(name: url.deletingPathExtension().lastPathComponent, text: text, ext: url.pathExtension,
                                 source: url.path))
    }

    /// Öffnet ein Projekt und macht dort weiter, wo man war.
    /// shortcut: Das Projekt liest nur seine Skriptkopie; Änderungen am Original kommen nicht an. Wenn das gebraucht
    /// wird, Versuche beim Öffnen über den Satztext den neuen Zeilen zuordnen.
    func open(_ folder: URL) throws {
        guard mode == .idle, !saving else { return }
        guard let file = Projects.read(folder) else { throw ProjectError.unreadable(folder.lastPathComponent) }
        stopPlayback()
        let parsed = try Projects.cues(folder, file)
        guard !parsed.isEmpty else { throw ScriptError.empty }
        save()
        projectFolder = folder
        project = file
        allCues = parsed
        lineIDs = []
        scriptTakes = Dictionary(uniqueKeysWithValues: file.takes.compactMap { key, take in
            Int(key).flatMap { parsed.indices.contains($0) ? ($0, take) : nil }
        })
        sources = file.raw.map { folder.appendingPathComponent("Rohaufnahmen").appendingPathComponent($0) }
        loudnessCounts = Dictionary(uniqueKeysWithValues: (file.loudness ?? [:]).compactMap { key, n in Int(key).map { ($0, n) } })
        var seen = Set<String>()
        speakers = parsed.map(\.speaker).filter { !$0.isEmpty && seen.insert($0).inserted }
        status = nil
        segments = Projects.videos(folder)
        follower = makeFollower(language: ScriptParser.language(of: parsed))
        let line = file.line
        person = file.person.flatMap { speakers.contains($0) ? $0 : nil }
        index = lineIDs.firstIndex(of: line) ?? lineIDs.firstIndex { $0 > line } ?? 0
        save()
        // Fehlt eine Rohdatei, fehlen ihre Sätze; sie lassen sich neu aufnehmen.
        let missing = Set(scriptTakes.values.map(\.source).filter { !FileManager.default.fileExists(atPath: sources[$0].path) })
        if !missing.isEmpty {
            scriptTakes = scriptTakes.filter { !missing.contains($0.value.source) }
            save()
            status = "Einige Rohaufnahmen fehlen im Projektordner. Ihre Sätze sind wieder offen."
        }
        // Wurde die App beim Aufnehmen oder Speichern beendet, ist das Video älter als die Aufnahmen darin.
        let used = cues.indices.compactMap(take).map { sources[$0.source] }
        let date = { (url: URL) in (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
        if let video = videoURL, let newest = used.compactMap(date).max(), (date(video) ?? .distantPast) < newest {
            Task {
                saving = true
                await exportSession()
                saving = false
            }
        }
    }

    func openProject(_ folder: URL) {
        do { try open(folder) } catch { status = error.localizedDescription }
    }

    /// Speichert und zeigt wieder die Projektliste.
    func closeProject() {
        guard mode == .idle, !saving, projectFolder != nil else { return }
        stopPlayback()
        save()
        projectFolder = nil
        project = nil
        allCues = []
        scriptTakes = [:]
        sources = []
        loudnessCounts = [:]
        segments = []
        syncVideo()
        speakers = []
        status = nil
        person = nil
        refreshProjects()
    }

    private func applyFilter() {
        lineIDs = allCues.indices.filter { person == nil || allCues[$0].speaker == person }
        cues = lineIDs.map { allCues[$0] }
        index = 0
        spoken = []
        browse = nil
        lastVideo = videoURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        save()
    }

    /// Schreibt den Stand ins Projekt. Nach jedem fertigen Satz, damit nach einem Absturz nur der angefangene fehlt.
    private func save() {
        guard let folder = projectFolder, var file = project else { return }
        file.person = person
        file.line = lineIDs.indices.contains(index) ? lineIDs[index] : 0
        file.raw = sources.map(\.lastPathComponent)
        file.takes = Dictionary(uniqueKeysWithValues: scriptTakes.map { (String($0.key), $0.value) })
        file.loudness = loudnessCounts.isEmpty ? nil : Dictionary(uniqueKeysWithValues: loudnessCounts.map { (String($0.key), $0.value) })
        guard file != project else { return }
        do {
            try Projects.write(file, to: folder)
            project = file
        } catch {
            status = "Projekt konnte nicht gespeichert werden: \(error.localizedDescription)"
        }
    }

    func refreshProjects() {
        projects = Projects.folders().compactMap { folder in
            guard let file = Projects.read(folder),
                  let text = try? String(contentsOf: folder.appendingPathComponent(file.script), encoding: .utf8) else { return nil }
            let changed = (try? folder.appendingPathComponent("Projekt.json").resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            return ProjectSummary(folder: folder, recorded: file.takes.count, total: ScriptParser.parse(text).count, changed: changed)
        }
        .sorted { $0.changed > $1.changed }
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
        panel.message = "Skript als Textdatei wählen (.txt oder .md)"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try load(url) } catch { status = error.localizedDescription }
    }

    private func makeFollower(language: String?) -> SpeechFollower {
        let follower = SpeechFollower(language: language)
        follower.onWords = { [weak self] words in self?.heard(words) }
        follower.onFinal = { [weak self] words in self?.refineRestart(words) }
        follower.onError = { [weak self] message in self?.status = message }
        recorder.onAudio = { [weak follower, meter] buffer in
            follower?.append(buffer)
            meter.append(buffer)
        }
        return follower
    }

    // MARK: Kamera und Mikrofon

    func startDevices() async {
        if let problem = await recorder.start(cameraID: cameraID, microphoneID: microphoneID) { status = problem }
    }

    private func applyDevices() {
        guard !isRecordingSession else { return }
        recorder.configure(cameraID: cameraID, microphoneID: microphoneID)
    }

    func showSystemCameraEffects() {
        AVCaptureDevice.showSystemUserInterface(.videoEffects)
    }

    // MARK: Ablauf

    /// Startet das Mitlesen; mit `record` auch die Aufnahme, ab dem gewählten Satz. Ohne `redo` werden danach die
    /// Sätze aufgenommen, die noch fehlen. Mit `redo` werden dieser Satz, sein Abschnitt oder alles ab hier der Reihe
    /// nach neu aufgenommen; danach wird von selbst gespeichert.
    func start(record: Bool, redo: Redo? = nil) async {
        guard mode == .idle, !cues.isEmpty, !saving, !record || projectFolder != nil else { return }
        // Erst nach der Spracherkennung fragen, damit der Dialog nicht mit aufgenommen wird.
        stopPlayback()
        let canListen = await SpeechFollower.authorize()
        guard mode == .idle else { return }
        status = nil
        pitchCounts = [:]
        tempoCounts = [:]
        if record {
            switch redo {
            case nil: plan = nil
            case .sentence: plan = index...index
            case .section:
                let block = section ?? index..<(index + 1)
                index = block.lowerBound
                plan = block.lowerBound...(block.upperBound - 1)
            case .rest: plan = index...(cues.count - 1)
            }
            firstNewSource = sources.count
            guard beginSource() else { plan = nil; return }
            snapshot = scriptTakes
            // Am Anfang einer Aufnahme fällt alles weg, bis man zu sprechen beginnt.
            attempt = (index, 0, true)
            recorded = 0
            sessionStart = index
        }
        run(recording: record, canListen: canListen)
    }

    private func run(recording: Bool, canListen: Bool) {
        resumeAt = nil
        wordEvents = []
        mode = recording ? .recording : .following
        if recording { recordingStart = Date(timeIntervalSinceNow: -recorded) }
        if canListen {
            listenFresh()
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        } else {
            status = "Spracherkennung nicht erlaubt (Systemeinstellungen > Datenschutz & Sicherheit > Spracherkennung). Mit Pfeiltaste rechts weiter."
        }
    }

    /// Hält die Aufnahme an, ohne zu speichern. War der Satz fast ganz gesagt, geht es danach mit dem nächsten
    /// fehlenden weiter, sonst mit diesem Satz von vorn.
    func pause() async {
        guard mode == .recording, !finishing else { return }
        if await halt(to: .paused), let next = upcomingIndex {
            index = next
            resumeAt = nil
        }
        spoken = []
    }

    /// Nimmt nach einer Pause ins selbe Video weiter auf, ab der angezeigten Zeile.
    func resume() async {
        guard mode == .paused, !finishing else { return }
        let canListen = await SpeechFollower.authorize()
        guard mode == .paused, beginSource() else { return }
        status = nil
        let back = resumeAt
        attempt = (index, 0, true)
        run(recording: true, canListen: canListen)
        resumeAt = back
    }

    /// Beendet. Bei einer Aufnahme wird das Video gespeichert.
    func stop() async {
        guard mode != .idle, !finishing else { return }
        let session = isRecordingSession
        await halt(to: .idle)
        recorded = 0
        plan = nil
        guard session else { return }
        saving = true
        await exportSession()
        saving = false
        snapshot = nil
        save()
    }

    /// Verwirft, was seit dem Start der Aufnahme aufgenommen wurde. Ältere Aufnahmen und das Video bleiben.
    func cancel() async {
        guard isRecordingSession, !finishing else { return }
        await halt(to: .idle)
        recorded = 0
        plan = nil
        if let snapshot { scriptTakes = snapshot }
        snapshot = nil
        for url in sources[min(firstNewSource, sources.count)...] { try? FileManager.default.removeItem(at: url) }
        index = sessionStart
        spoken = []
        status = "Aufnahme verworfen. Die Sätze sind wieder wie vor dem Start."
        save()
    }

    /// Was Abbrechen verwirft, für die Rückfrage. nil, wenn es nichts zu verlieren gibt.
    var cancelWarning: String? {
        snapshot == nil || snapshot == scriptTakes ? nil
            : "Was du seit dem Start aufgenommen hast, geht verloren. Vorher aufgenommene Sätze bleiben."
    }

    /// Hält Mitlesen und Aufnahme an und schließt die laufende Rohdatei ab. Ein angefangener Satz zählt, wenn er
    /// noch keinen Versuch hat oder fast ganz gesagt war. Gibt zurück, ob er fast ganz gesagt war.
    @discardableResult
    private func halt(to next: Mode) async -> Bool {
        let wasRecording = mode == .recording
        let nearlyDone = current.map { Double(spoken.count) >= Double($0.words.count) * 0.7 } ?? false
        if wasRecording, let attempt, let end = recorder.elapsed() {
            // Ein abgebrochener Versuch ersetzt keinen fertigen, außer der Satz war schon fast ganz gesagt.
            if take(attempt.line) == nil || nearlyDone { finishLine(at: end) }
        }
        attempt = nil
        refine = nil
        timer?.invalidate()
        timer = nil
        follower?.stop()
        if let recordingStart { recorded = -recordingStart.timeIntervalSinceNow }
        recordingStart = nil
        pitch = nil
        wordsPerMinute = nil
        loudness = nil
        pitchSide = Settled(0, needed: 3)
        tempoSide = Settled(0, needed: 3)
        loudnessSide = Settled(0, needed: 3)
        mode = next
        save()
        guard wasRecording else { return nearlyDone }
        finishing = true
        defer { finishing = false }
        do {
            try await recorder.finishRecording()
        } catch RecorderError.nothingRecorded {
            // Angehalten, bevor das erste Bild kam: Es gibt nichts Neues.
        } catch {
            status = "Aufnahme fehlgeschlagen: \(error.localizedDescription)"
        }
        return nearlyDone
    }

    /// Schreibt das Video aus den Versuchen aller angezeigten Zeilen, in Skriptreihenfolge.
    private func exportSession() async {
        guard let videoURL else { return }
        let parts = Cuts.join(cues.indices.compactMap(take).map { Cuts.Part(source: $0.source, range: $0.range) })
        guard !parts.isEmpty else { return }
        do {
            try await Recorder.export(parts.map { (sources[$0.source], $0.range) }, to: videoURL)
            lastVideo = videoURL
            status = "Video gespeichert: \(videoURL.lastPathComponent)"
        } catch {
            status = "Video konnte nicht gespeichert werden (\(error.localizedDescription)). Die Aufnahmen bleiben im Projekt; nach der nächsten Aufnahme versucht Lectern es wieder."
        }
    }

    /// Nächste Zeile (Taste).
    func forward() {
        if playback != nil { return skip(1) }
        guard advance() else { return }
        listenFresh(keepPrevious: true)
    }

    /// Vorige Zeile. In der Aufnahme wird sie neu aufgenommen, danach geht es hier weiter.
    func back() {
        guard !cues.isEmpty, !saving else { return }
        if playback != nil { return skip(-1) }
        guard index > 0 else { return retake() }
        if isRecordingSession { return select(index - 1) }
        index -= 1
        if isRunning { listenFresh() } else { spoken = [] }
    }

    /// Aktuelle Zeile noch einmal von vorn. In der Aufnahme fällt der angefangene Versuch heraus.
    func retake() {
        guard isRunning else { return }
        if mode == .recording { attempt = (index, recorder.elapsed() ?? 0, true) }
        listenFresh()
    }

    /// Klick auf einen Satz in der Zeitleiste oder im Text. In der Aufnahme wird er (neu) aufgenommen, danach geht
    /// es dort weiter, wo man war. Sonst wird er gewählt; ist er aufgenommen, lässt er sich dann neu aufnehmen.
    func select(_ line: Int) {
        guard cues.indices.contains(line), !saving else { return }
        switch mode {
        case .recording:
            guard line != index else { return retake() }
            // Ein Sprung nach vorn zu einem neuen Satz ist ein Weiterlesen ab dort; alles andere ein Einschub.
            resumeAt = line > index && take(line) == nil ? nil : (resumeAt ?? index)
            attempt = (line, recorder.elapsed() ?? 0, true)
            index = line
            listenFresh()
        case .following:
            index = line
            listenFresh()
        case .paused:
            // Fortsetzen beginnt mit diesem Satz. War er schon aufgenommen, geht es danach dort weiter, wo man war.
            resumeAt = line > index && take(line) == nil ? nil : (resumeAt ?? index)
            index = line
            spoken = []
        case .idle:
            index = line
            spoken = []
            // In der Wiedergabe springt das Video zum Satz; ohne Aufnahme gibt es dort nichts zu sehen.
            if let playback {
                if let span = playback.spans.first(where: { $0.line == line }) {
                    playback.player.seek(to: CMTime(seconds: span.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                } else {
                    stopPlayback()
                }
            }
        }
    }

    /// Was ein Klick auf diesen Satz tut, als kurzer Hinweis.
    func clickHint(_ line: Int) -> String {
        switch mode {
        case .recording: line == index ? "Klick beginnt den Satz von vorn" : "Klick nimmt den Satz neu auf"
        case .following: "Klick springt zu diesem Satz"
        case .paused: line == index ? "Hier geht es weiter" : "Klick: Fortsetzen beginnt mit diesem Satz"
        case .idle: "Klick wählt diesen Satz"
        }
    }

    /// Ob ein Satz aufgenommen ist. Beim Neuaufnehmen gilt ein Satz des Bereichs erst wieder als fertig, wenn er
    /// neu aufgenommen ist.
    func isDone(_ line: Int) -> Bool {
        guard let take = take(line) else { return false }
        guard let plan, plan.contains(line), let snapshot else { return true }
        return snapshot[lineIDs[line]] != take
    }

    // MARK: Videosegmente

    /// Was beim Sprechen stumm links neben der Kamera läuft, aus Videos.json. Leer bei reinen Textprojekten.
    private(set) var segments: [VideoSegment] = []
    let segmentPlayer = SegmentPlayer()
    /// Ob Claude und Codex den MCP-Helfer kennen; die Knöpfe dafür stehen auf der Projektliste.
    let connections = Connections()
    var hasVideos: Bool { !segments.isEmpty }

    // MARK: Wiedergabe

    /// Das Video im Hauptfenster. Ein Player liefert Präsentation (oben) und Aufnahme (unten) übereinander; das
    /// Präsentationsfeld und das Kamerafeld zeigen je ihren Teil, so laufen beide genau gleich.
    struct Playback {
        let player: AVPlayer
        let size: CGSize
        /// Ab dieser Höhe im Bild beginnt die Aufnahme.
        let split: Double
        /// Wann im Video welcher Satz läuft.
        let spans: [(line: Int, start: Double, end: Double)]
    }
    private(set) var playback: Playback?
    /// Wie viele Wörter des laufenden Satzes schon gesagt sind, gleichmäßig über seine Aufnahme verteilt.
    private(set) var playedWords: Double?
    @ObservationIgnored private var playObserver: Any?

    /// Spielt alle aufgenommenen Sätze in Skriptreihenfolge ab, ab dem gewählten; ist es der letzte, von vorn.
    func play() async {
        let lines = cues.indices.compactMap { i in recording(of: i).map { (line: i, take: $0, slide: segmentVideo(of: i)) } }
        guard mode == .idle, !lines.isEmpty else { return }
        stopPlayback()
        do {
            let built = try await PreviewVideo.item(lines.map { ($0.take, $0.slide) })
            var time = 0.0
            let spans = lines.map { line in
                let end = time + line.take.range.upperBound - line.take.range.lowerBound
                defer { time = end }
                return (line: line.line, start: time, end: end)
            }
            let player = AVPlayer(playerItem: built.item)
            let from = spans.first { $0.line >= index && $0.line != spans.last?.line }?.start ?? 0
            await player.seek(to: CMTime(seconds: from, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            guard mode == .idle, playback == nil else { return }
            playback = Playback(player: player, size: built.size, split: built.split, spans: spans)
            played(to: from)
            playObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
                MainActor.assumeIsolated { self?.played(to: time.seconds) }
            }
            player.play()
        } catch {
            status = "Das Video ließ sich nicht abspielen (\(error.localizedDescription))."
        }
    }

    func stopPlayback() {
        guard let playback else { return }
        playback.player.pause()
        if let playObserver { playback.player.removeTimeObserver(playObserver) }
        playObserver = nil
        self.playback = nil
        playedWords = nil
    }

    /// Text und Zeitleiste folgen dem Video. Am Ende hört die Wiedergabe auf.
    private func played(to time: Double) {
        guard let playback, let span = playback.spans.last(where: { $0.start <= time + 0.01 }) else { return }
        if span.line != index {
            index = span.line
            spoken = []
        }
        let share = min(1, max(0, (time - span.start) / max(0.01, span.end - span.start)))
        playedWords = Double(cues[span.line].words.count) * share
        if playback.player.rate == 0, time >= (playback.spans.last?.end ?? 0) - 0.05 { stopPlayback() }
    }

    /// In der Wiedergabe zum nächsten oder vorigen aufgenommenen Satz.
    private func skip(_ step: Int) {
        guard let spans = playback?.spans, let here = spans.firstIndex(where: { $0.line == index }),
              spans.indices.contains(here + step) else { return }
        select(spans[here + step].line)
    }

    /// Datei und Zeitbereich, die zu einem angezeigten Satz laufen, oder nil, wenn es keine gibt.
    func segmentVideo(of line: Int) -> (url: URL, range: ClosedRange<Double>)? {
        guard let folder = projectFolder, lineIDs.indices.contains(line) else { return nil }
        let id = lineIDs[line]
        guard let segment = segments.first(where: { ($0.first...$0.last).contains(id) }) else { return nil }
        let words = (segment.first...segment.last).map { allCues.indices.contains($0) ? allCues[$0].words.count : 1 }
        let ranges = segment.ranges(words: words)
        guard ranges.indices.contains(id - segment.first) else { return nil }
        return (folder.appendingPathComponent("Videos").appendingPathComponent(segment.file), ranges[id - segment.first])
    }

    private func reloadVideos() {
        guard let folder = projectFolder else { return }
        let fresh = Projects.videos(folder)
        guard fresh != segments else { return }
        segments = fresh
        syncVideo()
    }

    /// Zeigt das Stück zum aktuellen Satz: beim Mitlesen und Aufnehmen läuft es, sonst steht das erste Bild.
    private func syncVideo() {
        segmentPlayer.show(segmentVideo(of: index), playing: isRunning)
    }

    /// Wo der aufgenommene Versuch eines Satzes liegt, für die Vorschau.
    func recording(of line: Int) -> (url: URL, range: ClosedRange<Double>)? {
        guard let take = take(line), sources.indices.contains(take.source) else { return nil }
        return (sources[take.source], take.range)
    }

    /// Geht eine Zeile weiter; in der Aufnahme zur nächsten, die noch fehlt. Ist keine mehr übrig, wird gestoppt.
    /// Gibt zurück, ob es weitergeht.
    private func advance() -> Bool {
        guard !cues.isEmpty, !saving else { return false }
        var next = index + 1
        if mode == .recording {
            let boundary = recorder.lineStart() ?? recorder.elapsed() ?? 0
            next = upcomingIndex ?? cues.count
            finishLine(at: boundary)
            resumeAt = nil
            if next < cues.count { attempt = (next, boundary, next != index + 1) }
        }
        guard next < cues.count else {
            guard isRunning else { return false }
            if mode == .following { status = "Ende des Skripts." }
            Task { await stop() }
            return false
        }
        repeatable = index
        index = next
        spoken = []
        return true
    }

    /// Schließt den laufenden Versuch bei `end` ab; er wird der Versuch seiner Zeile.
    private func finishLine(at end: Double) {
        guard let attempt else { return }
        self.attempt = nil
        // Nach einem Sprung fällt die Stille vor dem Satz immer weg. Sonst nur bei einer echten Pause: Wer zwischen zwei
        // Sätzen länger als 1,5 s schweigt, bekommt dort einen Schnitt. Natürliche Satzpausen (gemessen bis etwa 1 s)
        // bleiben, wie sie gesprochen wurden, damit nicht jeder Satz einen Schnitt hat.
        // Was lange vor dem ersten erkannten Wort zu hören war (Schritte, Rascheln, der Klick auf Aufnehmen), ist noch
        // kein Sprechen. Gesucht wird erst ab der Pause vor diesem Wort.
        var from = attempt.start
        if attempt.line == index, arrivals.indices.contains(lineStart) {
            from = min(recorder.speechBound(heardAt: arrivals[lineStart], after: attempt.start), max(attempt.start, end - 0.3))
        }
        let speech = recorder.speechStart(after: from, until: end)
        let start = attempt.trim || speech - attempt.start > 1.5 ? speech : attempt.start
        guard end - start > 0.2, lineIDs.indices.contains(attempt.line) else { return }
        let take = Take(source: sources.count - 1, range: start...end)
        scriptTakes[lineIDs[attempt.line]] = take
        if restartedLine == attempt.line {
            refine = (attempt.line, take)
            if status == restartNote(attempt.line) { status = nil }
        }
        restartedLine = nil
        save()
    }

    // MARK: Neuer Anlauf

    /// Die Zeile `line` beginnt ab dem gehörten Wort `word` von vorn. In der Aufnahme fällt alles davor aus ihrem
    /// Versuch. War es die Zeile davor, wird sie neu aufgenommen; danach geht es mit der aktuellen weiter.
    private func startOver(_ line: Int, at word: Int) {
        repeatable = nil
        if mode == .recording, let start = restartPoint(word) {
            if line != index { resumeAt = resumeAt ?? index }
            attempt = (line, start, true)
            restartedLine = line
            status = restartNote(line)
        }
        index = line
        lineStart = word
        progress = Matcher.Progress()
        spoken = []
        update()
    }

    private func restartNote(_ line: Int) -> String {
        "Neuer Anlauf bei „\(cues[line].words.prefix(3).joined(separator: " ")) …“: Ins Video kommt nur er."
    }

    /// Wo in der Aufnahme der neue Anlauf beginnt, der mit dem gehörten Wort `word` anfängt.
    private func restartPoint(_ word: Int) -> Double? {
        guard heardWords.indices.contains(word) else { return nil }
        if let time = heardWords[word].time { return recorder.restartPoint(onset: time.lowerBound) }
        guard arrivals.indices.contains(word) else { return nil }
        let before = word > 0 ? heardWords[word - 1].time.flatMap { recorder.recordingTime($0.upperBound) } : nil
        return recorder.restartPoint(heardAt: arrivals[word], after: before)
    }

    /// Die Erkennung hat die Wörter nach einem Zeilenwechsel mit Zeiten nachgeliefert. Begann der letzte Versuch mit
    /// einem Neuanfang, sitzt sein Schnitt jetzt genau vor dem neuen Anlauf statt an der geschätzten Stelle.
    private func refineRestart(_ words: [SpeechFollower.Word]) {
        guard let refine else { return }
        self.refine = nil
        guard mode == .recording, refine.take.source == sources.count - 1, lineIDs.indices.contains(refine.line),
              scriptTakes[lineIDs[refine.line]] == refine.take,
              let first = Matcher.restart(of: cues[refine.line].words, in: words.map(\.text)),
              let time = words[first].time, let point = recorder.restartPoint(onset: time.lowerBound) else { return }
        let end = refine.take.range.upperBound
        let start = recorder.speechStart(after: point, until: end)
        guard end - start > 0.2 else { return }
        scriptTakes[lineIDs[refine.line]] = Take(source: refine.take.source, range: start...end)
        save()
    }

    // MARK: Dateien

    /// Hier lagen Rohdateien in Versionen vor den Projekten.
    private static var rawFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lectern/Rohaufnahmen")
    }

    /// Beginnt eine neue Rohdatei im Projektordner.
    private func beginSource() -> Bool {
        guard let folder = projectFolder?.appendingPathComponent("Rohaufnahmen") else { return false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let url = folder.appendingPathComponent("\(formatter.string(from: .now)) \(UUID().uuidString.prefix(4)).mov")
            sources.append(url)
            recorder.startRecording(to: url)
            return true
        } catch {
            status = "Ordner für die Aufnahme konnte nicht angelegt werden: \(error.localizedDescription)"
            return false
        }
    }

    /// Rohdateien aus Versionen vor den Projekten, die noch da sind, stammen von einem Absturz oder Beenden während der Aufnahme. Sie kommen
    /// in den Filme-Ordner, damit man sie noch hat.
    private func rescueLeftovers() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.rawFolder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        guard !files.isEmpty, let folder = try? moviesFolder() else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        for file in files where file.pathExtension == "mov" {
            let date = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .now
            let target = folder.appendingPathComponent("Rohaufnahme \(formatter.string(from: date)) \(file.lastPathComponent.prefix(4)).mov")
            try? FileManager.default.moveItem(at: file, to: target)
        }
        status = "Eine unterbrochene Aufnahme liegt als Rohaufnahme im Ordner Filme/Lectern."
    }

    /// Erkennung neu beginnen, z. B. nach einer Pause oder einem Sprung. Danach zählt nur, was neu gesagt wird.
    /// `keepPrevious`: direkt nach dem Weiterblättern, die Zeile davor lässt sich dann noch neu beginnen.
    private func listenFresh(keepPrevious: Bool = false) {
        progress = Matcher.Progress()
        spoken = []
        heardWords = []
        arrivals = []
        lineStart = 0
        restartedLine = nil
        if !keepPrevious { repeatable = nil }
        lastHeard = .now
        taskWords = 0
        guard isRunning else { return }
        let upcoming = cues[index..<min(index + 4, cues.count)].flatMap(\.words)
        let hintWords = upcoming.map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { $0.count >= 5 }
        let hints = Array(NSOrderedSet(array: hintWords)).compactMap { $0 as? String }
        follower?.restart(hints: Array(hints.prefix(100)))
    }

    private func heard(_ words: [SpeechFollower.Word]) {
        guard isRunning else { return }
        heardWords = words
        if arrivals.count < words.count {
            arrivals += Array(repeating: recorder.elapsed() ?? 0, count: words.count - arrivals.count)
        }
        if heardWords.count > taskWords {
            wordEvents.append((Date.now.timeIntervalSinceReferenceDate, (wordEvents.last?.words ?? 0) + heardWords.count - taskWords))
            taskWords = heardWords.count
        }
        update()
        tick()
    }

    private func update() {
        guard let cue = current else { return }
        let words = heardWords[min(lineStart, heardWords.count)...].map(\.text)
        // Die Zeile noch einmal von vorn begonnen, oder gleich die davor: Es zählt der neue Anlauf.
        let others = [next?.words ?? []]
        if let first = Matcher.restart(of: cue.words, in: words, others: others), first > 0 {
            return startOver(index, at: lineStart + first)
        }
        if let line = repeatable, line != index, cues.indices.contains(line),
           let first = Matcher.restart(of: cues[line].words, in: words, others: [cue.words] + others) {
            return startOver(line, at: lineStart + first)
        }
        let updated = Matcher.progress(script: cue.words, next: next?.words ?? [], spoken: words)
        if updated != progress { lastHeard = .now; browse = nil }
        progress = updated
        spoken = updated.matched
    }

    private func tick() {
        guard isRunning else { return }
        let now = Date.now.timeIntervalSinceReferenceDate
        wordEvents.removeAll { $0.time < now - 15 }
        // Einmal pro Sekunde, in Schritten von 5: Die Erkennung liefert Wörter in Schüben, das soll nicht zappeln.
        if now - lastTempoUpdate >= 1 {
            lastTempoUpdate = now
            let tempo = Voice.wordsPerMinute(wordEvents)
            let shown = Voice.steady(tempo, shown: wordsPerMinute, threshold: 5, rounding: 5)
            if shown != wordsPerMinute { wordsPerMinute = shown }
            if let shown { tempoSide.update(Voice.side(of: shown, in: Voice.calmTempo)) }
            // Nur zählen, solange gesprochen wird, sonst zöge jede Pause das Tempo nach unten.
            if let tempo, let last = wordEvents.last, now - last.time < 1.5 { tempoCounts[Int(tempo.rounded()), default: 0] += 1 }
        }

        guard let cue = current else { return }
        let silence = Date.now.timeIntervalSince(lastHeard)
        guard Matcher.shouldAdvance(progress, scriptCount: cue.words.count, silence: silence) else { return }
        let carry = progress.nextFrom
        guard advance() else { return }
        if let carry {
            // Ohne Pause weitergelesen: Die Wörter, die schon zur neuen Zeile gehören, zählen dort weiter.
            lineStart += carry
            progress = Matcher.Progress()
            update()
        } else {
            listenFresh(keepPrevious: true)
        }
    }

    private func moviesFolder() throws -> URL {
        let folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lectern")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func revealLastVideo() {
        if let lastVideo { NSWorkspace.shared.activateFileViewerSelecting([lastVideo]) }
    }

    // MARK: Tastatur und Presenter

    /// Pfeiltasten und Bild-auf/ab (das senden die meisten Presenter): rechts/ab = weiter, links/auf = vorige Zeile,
    /// hoch = nochmal.
    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Nicht in Dialogen wie „Öffnen“ und nicht mit Befehlstasten.
            guard let self, NSApp.modalWindow == nil, !(event.window is NSPanel),
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return event }
            switch event.keyCode {
            case 124, 121, 125: self.forward()   // →, Bild ab, ↓
            case 123, 116: self.back()           // ←, Bild auf
            case 126: self.retake()              // ↑
            default: return event
            }
            return nil
        }
        // Scrollen blättert die Anzeige durch den Text, ohne die aktuelle Zeile zu ändern; erst ein Klick auf einen
        // Satz springt hin. Nicht in Menüs und Dialogen.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, NSApp.modalWindow == nil, event.window?.canBecomeMain == true, !self.cues.isEmpty else { return event }
            // Den Nachschwung nach dem Wischen auf dem Trackpad auslassen, sonst rauscht der Text weit übers Ziel.
            guard event.momentumPhase.isEmpty else { return nil }
            if event.phase == .began { self.scrolled = 0 }
            self.scrolled += event.scrollingDeltaY
            // Trackpad meldet Punkte, ein Mausrad Rasten: eine Zeile je 40 Punkte oder je Raste.
            let step = event.hasPreciseScrollingDeltas ? 40.0 : 1.0
            let lines = Int(self.scrolled / step)
            guard lines != 0 else { return nil }
            self.scrolled -= Double(lines) * step
            let top = min(max(0, (self.browseTop ?? self.index) - lines), self.cues.count - 1)
            self.browse = top == self.index ? nil : (self.index, top)
            return nil
        }
    }
}

struct ProjectSummary: Identifiable {
    let folder: URL
    let recorded: Int
    let total: Int
    let changed: Date
    var id: URL { folder }
    var name: String { folder.lastPathComponent }
}

enum ProjectError: LocalizedError {
    case unreadable(String)
    var errorDescription: String? {
        switch self { case .unreadable(let name): "Das Projekt „\(name)“ lässt sich nicht lesen: Projekt.json fehlt oder ist beschädigt." }
    }
}

/// Zielbereich der Tonhöhe.
enum VoiceRange: String, CaseIterable, Identifiable {
    case male, female
    var id: Self { self }

    var range: ClosedRange<Double> { self == .male ? Voice.male : Voice.female }

    var title: String {
        self == .male ? "Mann (Ziel 95 bis 120 Hz)" : "Frau (Ziel 170 bis 210 Hz)"
    }
}
