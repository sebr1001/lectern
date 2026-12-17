import Foundation
import Testing
@testable import LecternCore

@Test func parsesSectionsParagraphsAndSentences() {
    let raw = """
    # Anna

    Unser Thema ist die Serie.
    Sie spielt 1348 in Florenz, im
    Jahr der Pest. Die Schnabelmaske gab es erst im 17. Jahrhundert.

    # Ben
    Darf man über die **Pest** lachen?
    """
    let cues = ScriptParser.parse(raw)
    #expect(cues.map(\.text) == [
        "Unser Thema ist die Serie.",
        "Sie spielt 1348 in Florenz, im Jahr der Pest.",
        "Die Schnabelmaske gab es erst im 17. Jahrhundert.",
        "Darf man über die Pest lachen?",
    ])
    #expect(cues.map(\.section) == ["Anna", "Anna", "Anna", "Ben"])
    #expect(ScriptParser.language(of: cues) == "de")
}

@Test func followsExactReading() {
    let line = Cue(text: "Geschrieben hat es Giovanni Boccaccio, der die Pest von 1348 überlebt hat.").words
    let spoken = "geschrieben hat es Giovanni Boccacio der die Pest von 1348 überlebt hat".split(separator: " ").map(String.init)
    let p = Matcher.progress(script: line, spoken: spoken)
    #expect(p.matched.count == line.count)
    #expect(Matcher.shouldAdvance(p, scriptCount: line.count, silence: 0.5))
    // Mitten im Satz und ohne Pause noch nicht weiter.
    let half = Matcher.progress(script: line, spoken: Array(spoken.prefix(5)))
    #expect(!Matcher.shouldAdvance(half, scriptCount: line.count, silence: 0.5))
    #expect(!Matcher.shouldAdvance(half, scriptCount: line.count, silence: 1.2))
}

@Test func acceptsParaphrase() {
    let line = Cue(text: "Kurz zum Buch: Sieben junge Frauen und drei junge Männer verlassen Florenz und ziehen auf ein Landgut.").words
    // Umformuliert, Ende passt.
    let paraphrase = "also im Buch verlassen sieben Frauen und drei Männer die Stadt Florenz und gehen auf ein Landgut".split(separator: " ").map(String.init)
    let p = Matcher.progress(script: line, spoken: paraphrase)
    #expect(Matcher.shouldAdvance(p, scriptCount: line.count, silence: 0.5))
    // Ganz frei formuliert: geht erst nach einer längeren Pause weiter.
    let free = "das Buch handelt von zehn jungen Leuten die vor der Seuche aufs Land fliehen".split(separator: " ").map(String.init)
    let q = Matcher.progress(script: line, spoken: free)
    #expect(!Matcher.shouldAdvance(q, scriptCount: line.count, silence: 1.0))
    #expect(Matcher.shouldAdvance(q, scriptCount: line.count, silence: 2.0))
    // Zwei Wörter und Pause reichen nicht.
    let tooLittle = Matcher.progress(script: line, spoken: ["kurz", "zum"])
    #expect(!Matcher.shouldAdvance(tooLittle, scriptCount: line.count, silence: 3))
}

@Test func distanceAndSimilarity() {
    #expect(Matcher.distance("boccaccio", "boccacio") == 1)
    #expect(Matcher.similar("einen", "eine"))
    #expect(Matcher.similar(Matcher.normalize("Überlebt"), Matcher.normalize("uberlebt")))
    #expect(!Matcher.similar("die", "das"))
}

@Test func speakerComesFromHeading() {
    #expect(Cue(text: "x", section: "Anna, nach dem Vorspann").speaker == "Anna")
    #expect(Cue(text: "x", section: "Ben").speaker == "Ben")
    #expect(Cue(text: "x").speaker == "")
}

@Test func readingOnWithoutPauseAdvancesAndCarriesOver() {
    let line = Cue(text: "Kurz zum Buch: Sieben junge Frauen und drei junge Männer verlassen Florenz und ziehen auf ein Landgut.").words
    let next = Cue(text: "Dort erzählt zehn Tage lang jeder jeden Tag eine Geschichte.").words
    let spoken = "kurz zum Buch sieben junge Frauen und drei junge Männer verlassen Florenz und ziehen auf ein Landgut dort erzählt zehn".split(separator: " ").map(String.init)
    let p = Matcher.progress(script: line, next: next, spoken: spoken)
    #expect(p.nextStartHits == 3)
    #expect(p.nextFrom == 17)
    #expect(Matcher.shouldAdvance(p, scriptCount: line.count, silence: 0))
    // Mitten in der Zeile zählen Wörter der nächsten Zeile nicht, auch wenn sie vorkommen.
    let early = Matcher.progress(script: line, next: next, spoken: ["kurz", "zum", "dort", "erzählt"])
    #expect(early.nextStartHits == 0)
    #expect(!Matcher.shouldAdvance(early, scriptCount: line.count, silence: 0.5))
}

@Test func restartOfALine() {
    let line = Cue(text: "Im Jahr 1348 kam die Pest nach Florenz.").words
    let words = { (text: String) in text.split(separator: " ").map(String.init) }
    // Versprochen, dann von vorn.
    #expect(Matcher.restart(of: line, in: words("Im Jahr 1348 kam die Pech äh im Jahr 1348")) == 7)
    // Zweimal von vorn: Es zählt der letzte Anfang.
    #expect(Matcher.restart(of: line, in: words("im Jahr äh im Jahr 1348 kam im Jahr 1348 kam die")) == 7)
    // Nur einmal gelesen: Der Anfang steht vorn.
    #expect(Matcher.restart(of: line, in: words("Im Jahr 1348 kam die Pest nach Florenz")) == 0)
    // Kleine Fehler der Erkennung zählen nicht, ein anderes Wort schon.
    #expect(Matcher.restart(of: line, in: words("Im Jahr 1348 kam äh im Jahre 1348")) == 5)
    #expect(Matcher.restart(of: line, in: words("Im Jahr 1348 kam äh im Mai 1348")) == 0)
    #expect(Matcher.restart(of: line, in: words("kam die Pest")) == nil)
    // Steht der Anfang noch einmal in der Zeile oder in der nächsten, ist ein Neuanfang nicht sicher zu erkennen.
    let twice = Cue(text: "Die Pest kam, und die Pest kam wieder.").words
    #expect(Matcher.restart(of: twice, in: words("Die Pest kam und die Pest kam")) == nil)
    let next = Cue(text: "Nur so viel: Im Jahr 1348 begann es.").words
    #expect(Matcher.restart(of: line, in: words("äh Im Jahr 1348"), others: [next]) == nil)
    // Einwortzeilen haben keinen erkennbaren Anfang.
    #expect(Matcher.restart(of: ["Danke."], in: ["danke", "danke"]) == nil)
}

@Test func longestPauseBeforeARestart() {
    // Sprechen, 0,6 s Pause (der Neuanfang), dann Wörter mit einer kurzen Pause von 0,2 s dazwischen.
    let levels = stride(from: 0.0, to: 4.0, by: 0.02).map { t in
        Cuts.Level(time: t, duration: 0.02, db: (1.0..<1.6).contains(t) || (2.2..<2.4).contains(t) ? -60 : -20)
    }
    #expect(abs((Cuts.longestPause(in: levels, from: 0.5, to: 3.5) ?? 0) - 1.3) < 0.03)
    // Eine Pause, die bis zum Ende des Bereichs reicht, zählt auch.
    #expect(abs((Cuts.longestPause(in: levels, from: 1.9, to: 2.35) ?? 0) - 2.28) < 0.03)
    #expect(Cuts.longestPause(in: levels, from: 0, to: 0.9) == nil)
}

@Test func cutStartsInTheLastPause() {
    // 20-ms-Stücke: Sprechen bis 3,0 s, Pause 3,0–3,3 s, dann wieder Sprechen bis 4,0 s.
    let levels = stride(from: 0.0, to: 4.0, by: 0.02).map { t in
        Cuts.Level(time: t, duration: 0.02, db: (3.0..<3.3).contains(t) ? -60 : -20)
    }
    let point = Cuts.quietPoint(in: levels, before: 4.0)
    #expect(abs(point - 3.15) < 0.03)
    // Kurze Lücke zwischen zwei Wörtern zählt nicht als Pause.
    let noPause = stride(from: 0.0, to: 4.0, by: 0.02).map { t in
        Cuts.Level(time: t, duration: 0.02, db: (3.5..<3.56).contains(t) ? -60 : -20)
    }
    #expect(Cuts.quietPoint(in: noPause, before: 4.0) == 4.0)
}

@Test func joinMergesOnlyContinuousParts() {
    let parts = [
        Cuts.Part(source: 0, range: 0...4), Cuts.Part(source: 0, range: 4...9),   // Zeilen 1 und 2 am Stück
        Cuts.Part(source: 1, range: 2...5),                                       // Zeile 3 neu aufgenommen
        Cuts.Part(source: 0, range: 14...20),                                     // Zeile 4 wieder aus der ersten Datei
    ]
    #expect(Cuts.join(parts) == [
        Cuts.Part(source: 0, range: 0...9), Cuts.Part(source: 1, range: 2...5), Cuts.Part(source: 0, range: 14...20),
    ])
}

@Test func speechStartSkipsSilenceAfterJump() {
    let levels = stride(from: 0.0, to: 5.0, by: 0.02).map { t in
        Cuts.Level(time: t, duration: 0.02, db: t < 1.6 ? -62 : -22)
    }
    #expect(abs(Cuts.speechStart(in: levels, after: 0.2, until: 5) - 1.35) < 0.03)
    #expect(Cuts.speechStart(in: [], after: 0.2, until: 5) == 0.2)
}

@Test func pitchOfVoiceLikeSignals() {
    let rate = 16_000.0
    // Sägezahn mit Obertönen, wie eine Stimme; 64 ms Ausschnitt.
    func saw(_ f: Double) -> [Float] {
        (0..<1024).map { i in Float((Double(i) * f / rate).truncatingRemainder(dividingBy: 1) - 0.5) }
    }
    for f in [95.0, 130.0, 210.0, 320.0] {
        let measured = Voice.pitch(saw(f), sampleRate: rate)
        #expect(measured.map { abs($0 - f) < f * 0.01 } == true, "\(f) Hz gemessen als \(String(describing: measured))")
    }
    // Rauschen ist nicht stimmhaft.
    var seed: UInt64 = 42
    let noise = (0..<1024).map { _ -> Float in
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int64(bitPattern: seed >> 11) % 1000) / 1000
    }
    #expect(Voice.pitch(noise, sampleRate: rate) == nil)
}

@Test func steadyIgnoresSmallChanges() {
    #expect(Voice.steady(131.4, shown: nil, threshold: 3) == 131)
    #expect(Voice.steady(133.9, shown: 131, threshold: 3) == 131)
    #expect(Voice.steady(134.2, shown: 131, threshold: 3) == 134)
    #expect(Voice.steady(nil, shown: 131, threshold: 3) == 131)
    #expect(Voice.steady(143, shown: 140, threshold: 5, rounding: 5) == 140)
    #expect(Voice.steady(146, shown: 140, threshold: 5, rounding: 5) == 145)
}

@Test func loudnessTargetIsOwnMedian() {
    // Schlüssel in Viertel-dB: -96 ist -24 dB.
    #expect(Voice.loudnessTarget([-96: 19]) == nil)
    #expect(Voice.loudnessTarget([-120: 5, -96: 12, -48: 8]) == -27 ... -21)
    #expect(Voice.loudnessTarget([-120: 10, -80: 10]) == -33 ... -27)
    #expect(Voice.median(of: [:]) == nil)
    #expect(Voice.median(of: [-161: 1], step: 0.25) == -40.25)
}

@Test func settledWaitsForRepeats() {
    var side = Settled(0, needed: 3)
    for next in [1, 1, 0, 1, 1] { side.update(next) }
    #expect(side.value == 0)
    side.update(1)
    #expect(side.value == 1)
    side.update(-1)
    side.update(1)
    #expect(side.value == 1)
}

@Test func wordsPerMinuteCapsPauses() {
    // 2 Wörter pro Sekunde über 10 s = 120 pro Minute.
    let steady = (0...10).map { (time: Double($0), words: $0 * 2) }
    #expect(abs((Voice.wordsPerMinute(steady) ?? 0) - 120) < 0.5)
    // Eine Pause von 8 s zählt nur 1,2 s.
    var paused = steady
    paused.append((time: 18, words: 22))
    #expect(abs((Voice.wordsPerMinute(paused) ?? 0) - 22.0 / 11.2 * 60) < 0.5)
    #expect(Voice.wordsPerMinute([(time: 0, words: 0), (time: 1, words: 2)]) == nil)
    #expect(Voice.median([3, 1, 2]) == 2)
}

@Test func segmentSplitsByWordsOrMarks() {
    var segment = VideoSegment(file: "a.mov", first: 4, last: 6, duration: 12, starts: nil, source: "q.mov", sourceRange: 30...42)
    // Wörter 2, 4, 2: ein Viertel, die Hälfte, ein Viertel der Zeit.
    #expect(segment.ranges(words: [2, 4, 2]) == [0...3, 3...9, 9...12])
    segment.starts = [0, 5, 11]
    #expect(segment.ranges(words: [2, 4, 2]) == [0...5, 5...11, 11...12])
    // Falsche Anzahl: nach Wörtern.
    segment.starts = [0, 5]
    #expect(segment.ranges(words: [1, 1, 1]) == [0...4, 4...8, 8...12])
}

@Test func createsProjectFolders() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    Projects.folder = root
    let a = try Projects.create(name: "Folge 1/2: Pest", text: "# Anna\n\nErster Satz. Zweiter Satz.", ext: "md", source: "")
    let b = try Projects.create(name: "Folge 1/2: Pest", text: "Noch einer.", ext: "", source: "")
    #expect(a.lastPathComponent == "Folge 1-2- Pest")
    #expect(b.lastPathComponent == "Folge 1-2- Pest 2")
    let file = try #require(Projects.read(a))
    #expect(file.script == "Skript.md")
    #expect(try Projects.cues(a, file).map(\.text) == ["Erster Satz.", "Zweiter Satz."])
    #expect(Projects.folders().count == 2)
    #expect(throws: ScriptError.self) { try Projects.create(name: "Leer", text: "# Nur Überschrift", ext: "txt", source: "") }
}
