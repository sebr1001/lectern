import Foundation

/// Gleicht das Gesprochene mit der aktuellen Zeile ab. Der Wortlaut muss nicht stimmen:
/// Es reicht, wenn ungefähr der Inhalt gesagt wurde oder ungefähr so viel gesprochen wurde, wie dasteht.
public enum Matcher {
    public struct Progress: Equatable, Sendable {
        /// Indizes der Wörter der aktuellen Zeile, die schon gesagt wurden.
        public var matched: Set<Int> = []
        /// Anzahl aller erkannten Wörter, auch der frei formulierten.
        public var spokenCount: Int = 0
        /// Das letzte inhaltliche Wort der Zeile (mindestens vier Buchstaben) wurde gesagt.
        public var reachedEnd = false
        /// Ab diesem gesprochenen Wort wurde schon die nächste Zeile gelesen.
        public var nextFrom: Int?
        /// Wie viele der ersten fünf Wörter der nächsten Zeile schon gesagt wurden.
        public var nextStartHits = 0

        public init() {}
    }

    public static func normalize<S: StringProtocol>(_ word: S) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// Zwei Wörter gelten als gleich, wenn sie gleich sind, eines eine Beugung des anderen ist
    /// („eine“/„einen“) oder die Erkennung sie leicht falsch geschrieben hat („Boccaccio“/„Boccacio“).
    static func similar(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let shorter = min(a.count, b.count)
        if shorter >= 4, a.hasPrefix(b) || b.hasPrefix(a) { return true }
        if shorter >= 5, distance(a, b) <= (shorter >= 8 ? 2 : 1) { return true }
        return false
    }

    /// Gesprochene Wörter den Skriptwörtern zuordnen. Bevorzugt wird die Stelle direkt nach dem zuletzt
    /// gesagten Wort; wer umstellt oder umformuliert, trifft die Wörter trotzdem irgendwo in der Zeile.
    /// `next` ist die folgende Zeile: Wer am Ende der aktuellen Zeile ohne Pause weiterliest, wird dort erkannt.
    public static func progress(script: [String], next: [String] = [], spoken: [String], window: Int = 6) -> Progress {
        let n = script.count
        let target = (script + next).map(normalize)
        let end = target.prefix(n).lastIndex(where: { $0.count >= 4 }) ?? max(n - 1, 0)
        var result = Progress()
        var used = Set<Int>()
        var pointer = 0
        for (k, raw) in spoken.enumerated() {
            let word = normalize(raw)
            guard !word.isEmpty else { continue }
            result.spokenCount += 1
            let free = { (i: Int) in !used.contains(i) && similar(target[i], word) }
            // Die nächste Zeile zählt erst, wenn man am Ende der aktuellen angekommen ist.
            let nextAllowed = pointer >= n - 2 || used.contains(end)
            let near = pointer..<max(pointer, min(pointer + window, nextAllowed ? target.count : n))
            guard let hit = near.first(where: free) ?? (0..<n).first(where: free) else { continue }
            used.insert(hit)
            pointer = max(pointer, hit + 1)
            if hit < n {
                result.matched.insert(hit)
            } else {
                if result.nextFrom == nil { result.nextFrom = k }
                if hit < n + 5 { result.nextStartHits += 1 }
            }
        }
        result.reachedEnd = n > 0 && result.matched.contains(end)
        return result
    }

    /// Wo in `spoken` die Zeile `script` zuletzt von vorn begonnen wurde: der Index des ersten Wortes dieses Anfangs,
    /// nil ohne Anfang. Ein Anfang sind die ersten drei Wörter der Zeile (bei zwei Wörtern beide) in dieser Folge.
    /// Stehen sie noch an anderer Stelle, in der Zeile selbst oder in einer aus `others`, gilt nichts als Neuanfang:
    /// Dann ließe sich ein Neuanfang nicht vom Weiterlesen unterscheiden.
    public static func restart(of script: [String], in spoken: [String], others: [[String]] = []) -> Int? {
        let own = script.map(normalize).filter { !$0.isEmpty }
        let opening = Array(own.prefix(3))
        guard opening.count >= 2 else { return nil }
        func opens(_ words: [String], at i: Int) -> Bool {
            i + opening.count <= words.count && opening.indices.allSatisfy { similar(words[i + $0], opening[$0]) }
        }
        if own.indices.dropFirst().contains(where: { opens(own, at: $0) }) { return nil }
        for other in others {
            let words = other.map(normalize).filter { !$0.isEmpty }
            if words.indices.contains(where: { opens(words, at: $0) }) { return nil }
        }
        let heard = spoken.indices.map { (index: $0, word: normalize(spoken[$0])) }.filter { !$0.word.isEmpty }
        let words = heard.map(\.word)
        return words.indices.last { opens(words, at: $0) }.map { heard[$0].index }
    }

    /// Entscheidet, ob die Zeile als gesagt gilt. `silence` ist die Zeit seit dem letzten erkannten Wort.
    public static func shouldAdvance(_ p: Progress, scriptCount: Int, silence: TimeInterval) -> Bool {
        guard scriptCount > 0, p.spokenCount > 0 else { return false }
        // Ohne Pause weitergelesen: Der Anfang der nächsten Zeile wurde schon gesagt.
        if p.nextStartHits >= 2 { return true }
        let coverage = Double(p.matched.count) / Double(scriptCount)
        // Das Ende der Zeile wurde gesagt.
        if p.reachedEnd, coverage >= 0.5, silence >= 0.3 { return true }
        // Der Großteil wurde gesagt, das Ende hat die Erkennung verpasst.
        if coverage >= 0.7, silence >= 0.8 { return true }
        // Frei formuliert: ungefähr so viel gesprochen wie dasteht, dann eine Pause.
        let enough = max(3, Int((Double(scriptCount) * 0.6).rounded()))
        if p.spokenCount >= enough, silence >= 1.5 { return true }
        return false
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let above = row[j]
                row[j] = a[i - 1] == b[j - 1] ? diagonal : min(diagonal, above, row[j - 1]) + 1
                diagonal = above
            }
        }
        return row[b.count]
    }
}
