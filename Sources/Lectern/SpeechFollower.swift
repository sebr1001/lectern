import AVFoundation
import Speech

/// Hört mit und liefert, was seit Beginn der aktuellen Zeile gesagt wurde. Pro Zeile läuft eine eigene Erkennung,
/// damit der Text nicht über Zeilen hinweg wächst.
final class SpeechFollower {
    struct Word: Equatable {
        var text: String
        /// Wann das Wort gesagt wurde, auf der Uhr der Aufnahme (Sekunden). Die Erkennung nennt das erst, wenn sie eine
        /// Äußerung abschließt: nach etwa 2 s Stille oder wenn die Erkennung endet. Bis dahin nil.
        var time: ClosedRange<Double>?
    }

    /// Eine Erkennung. Ihre Zeitstempel zählen ab dem ersten Ton, den sie bekommt.
    private final class Pass {
        let request = SFSpeechAudioBufferRecognitionRequest()
        var task: SFSpeechRecognitionTask?
        /// Zeit des ersten Tons auf der Uhr der Aufnahme; unter dem Lock des Followers.
        var audioStart: Double?
        /// Wörter aus Äußerungen, die die Erkennung abgeschlossen hat. Nach etwa 2 s Stille beginnt sie eine neue
        /// und liefert die alte nicht mehr mit; ohne diese Liste fehlten danach die Wörter vom Anfang der Zeile.
        var earlier: [Word]
        /// Die zuletzt abgeschlossene Äußerung. Sie kommt zu `earlier`, sobald die nächste beginnt.
        var closed: [Word]?

        init(earlier: [Word]) { self.earlier = earlier }

        var committed: [Word] { earlier + (closed ?? []) }

        /// Verbucht ein Ergebnis und gibt alle Wörter seit Beginn der Zeile zurück.
        func words(_ result: SFSpeechRecognitionResult, start: Double?) -> [Word] {
            let words = result.bestTranscription.segments.flatMap { segment in
                let time = segment.duration > 0
                    ? start.map { ($0 + segment.timestamp)...($0 + segment.timestamp + segment.duration) } : nil
                return segment.substring.split(whereSeparator: \.isWhitespace).map { Word(text: String($0), time: time) }
            }
            if let closed {
                // Geht die abgeschlossene Äußerung weiter, steht sie vorn im neuen Ergebnis; sonst begann eine neue.
                if !words.map(\.text).starts(with: closed.map(\.text)) { earlier += closed }
                self.closed = nil
            }
            if result.isFinal || words.contains(where: { $0.time != nil }) { closed = words }
            return earlier + words
        }
    }

    private let recognizer: SFSpeechRecognizer?
    private let lock = NSLock()
    /// Die Erkennung, die den Ton bekommt.
    private var pass: Pass?
    /// Ton, der beim Zeilenwechsel ankommt, während die vorige Erkennung ihr Ergebnis liefert. Zwei Erkennungen
    /// gleichzeitig gehen nicht: Die zweite bricht die erste ab, deren letzte Wörter wären dann verloren.
    private var waiting: [CMSampleBuffer]?
    /// Die Erkennung der vorigen Zeile, die gerade ihr Endergebnis liefert.
    private var finishing: Pass?
    private var hints: [String] = []

    /// Alle Wörter der aktuellen Zeile (Hauptthread).
    var onWords: (([Word]) -> Void)?
    /// Nach einem Zeilenwechsel: die Wörter seit dem vorigen Wechsel, jetzt mit Zeiten (Hauptthread).
    var onFinal: (([Word]) -> Void)?
    var onError: ((String) -> Void)?

    init(language: String?) {
        let supported = SFSpeechRecognizer.supportedLocales()
        let preferred = Locale(identifier: "\(language ?? "de")-\(Locale.current.region?.identifier ?? "")")
        let locale = supported.contains(preferred) ? preferred
            : supported.first { $0.language.languageCode?.identifier == (language ?? "de") } ?? Locale(identifier: "de-DE")
        recognizer = SFSpeechRecognizer(locale: locale)
        recognizer?.queue = .main
    }

    var languageName: String { recognizer.map { Locale.current.localizedString(forIdentifier: $0.locale.identifier) ?? $0.locale.identifier } ?? "?" }

    static func authorize() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    /// Wird vom Audio-Thread aufgerufen.
    func append(_ buffer: CMSampleBuffer) {
        let target: Pass? = lock.withLock {
            if waiting != nil {
                // Höchstens etwa 10 s; so lange braucht keine Erkennung für ihr Endergebnis.
                if waiting!.count < 500 { waiting!.append(buffer) }
                return nil
            }
            if let pass, pass.audioStart == nil { pass.audioStart = CMSampleBufferGetPresentationTimeStamp(buffer).seconds }
            return pass
        }
        target?.request.appendAudioSampleBuffer(buffer)
    }

    /// Neue Zeile: Erkennung von vorn beginnen. `hints` sind Wörter aus dem Skript, die die Erkennung bevorzugen soll.
    /// Die bisherige Erkennung endet und liefert ihr Ergebnis mit Zeiten über `onFinal`.
    func restart(hints: [String]) {
        self.hints = hints
        // Wartet schon eine neue Erkennung auf ihren Start, nimmt sie diese Hinweise.
        guard finishing == nil else { return }
        guard let old = live else { return startTask(earlier: []) }
        finishing = old
        lock.withLock {
            pass = nil
            waiting = []
        }
        old.request.endAudio()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.handOver(old, final: nil) }
    }

    func stop() {
        finishing?.task?.cancel()
        finishing = nil
        let old = lock.withLock {
            defer { pass = nil; waiting = nil }
            return pass
        }
        old?.task?.cancel()
    }

    private var live: Pass? { lock.withLock { pass } }

    /// Die Erkennung der vorigen Zeile ist fertig oder brauchte zu lange: Ergebnis weitergeben, die neue starten.
    private func handOver(_ old: Pass, final words: [Word]?) {
        guard finishing === old else { return }
        finishing = nil
        old.task?.cancel()
        if let words { onFinal?(words) }
        startTask(earlier: [])
    }

    private func startTask(earlier: [Word]) {
        guard let recognizer else {
            lock.withLock { waiting = nil }
            onError?("Spracherkennung für diese Sprache nicht verfügbar. Mit Pfeiltaste rechts weiter.")
            return
        }
        let previous = live
        let pass = Pass(earlier: earlier)
        pass.request.shouldReportPartialResults = true
        pass.request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        pass.request.taskHint = .dictation
        pass.request.contextualStrings = hints
        pass.task = recognizer.recognitionTask(with: pass.request) { [weak self, weak pass] result, error in
            guard let self, let pass else { return }
            let start = self.lock.withLock { pass.audioStart }
            if self.finishing === pass {
                // Zeilenwechsel: Es zählt nur noch das Endergebnis.
                if let result, result.isFinal { self.handOver(pass, final: pass.words(result, start: start)) }
                else if error != nil { self.handOver(pass, final: nil) }
                return
            }
            guard pass === self.live else { return }
            if let result {
                let words = pass.words(result, start: start)
                self.onWords?(words)
                // Die Erkennung endet nach längerer Stille; in derselben Zeile einfach weiterhören.
                if result.isFinal { self.startTask(earlier: words) }
            } else if let error {
                let code = (error as NSError).code
                // 1110 = nichts gesagt, 216/301 = abgebrochen: kein Fehler für den Nutzer.
                if ![1110, 216, 301].contains(code) { self.onError?("Spracherkennung: \(error.localizedDescription)") }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if pass === self.live { self.startTask(earlier: pass.committed) }
                }
            }
        }
        // Gewarteten Ton zuerst und noch unter dem Lock, damit kein neuer Ton davor landet.
        lock.withLock {
            self.pass = pass
            for buffer in waiting ?? [] {
                if pass.audioStart == nil { pass.audioStart = CMSampleBufferGetPresentationTimeStamp(buffer).seconds }
                pass.request.appendAudioSampleBuffer(buffer)
            }
            waiting = nil
        }
        previous?.task?.cancel()
    }
}
