import Foundation

/// Tonhöhe und Sprechtempo.
public enum Voice {
    /// Ziel für die Grundfrequenz beim Sprechen, eng gefasst, um den Durchschnitt und leicht darunter.
    /// Männer sprechen im Mittel mit 112 Hz (1154 Männer, Leipzig, Journal of Voice 2017); am attraktivsten
    /// bewertet wurden etwa 96 Hz (Saxton u. a., Behavioral Ecology 2016, künstlich verschobene Stimmen).
    /// Frauen sprechen im Mittel mit 169 Hz (dieselbe Leipziger Studie) bis 199 Hz (Sydney Voice Lab).
    public static let male: ClosedRange<Double> = 95...120
    public static let female: ClosedRange<Double> = 170...210
    /// Zielbereich für ruhiges Vorlesen und Präsentieren in Wörtern pro Minute. Ein Startwert, keine Norm.
    public static let calmTempo: ClosedRange<Double> = 110...150

    /// Grundfrequenz eines Ausschnitts in Hz nach dem YIN-Verfahren (de Cheveigné und Kawahara, 2002),
    /// oder nil, wenn der Ausschnitt nicht stimmhaft ist. Der Ausschnitt muss mindestens zwei Perioden der
    /// tiefsten Frequenz lang sein.
    public static func pitch(_ x: [Float], sampleRate: Double, range: ClosedRange<Double> = 60...400,
                             threshold: Float = 0.15) -> Double? {
        let minLag = Int(sampleRate / range.upperBound)
        let maxLag = Int(sampleRate / range.lowerBound)
        let width = x.count - maxLag
        guard minLag >= 2, width >= maxLag else { return nil }

        // Differenzfunktion und ihr kumulativ normiertes Mittel.
        var d = [Float](repeating: 0, count: maxLag + 2)
        x.withUnsafeBufferPointer { p in
            for lag in 1...maxLag + 1 where lag + width <= x.count {
                var sum: Float = 0
                for j in 0..<width {
                    let diff = p[j] - p[j + lag]
                    sum += diff * diff
                }
                d[lag] = sum
            }
        }
        var normalized = [Float](repeating: 1, count: d.count)
        var running: Float = 0
        for lag in 1..<d.count {
            running += d[lag]
            normalized[lag] = running > 0 ? d[lag] * Float(lag) / running : 1
        }

        // Erste Verzögerung unter der Schwelle, dann bis zum Tal hinab.
        var lag = minLag
        while lag <= maxLag, normalized[lag] >= threshold { lag += 1 }
        guard lag <= maxLag else { return nil }
        while lag + 1 <= maxLag, normalized[lag + 1] < normalized[lag] { lag += 1 }

        // Parabel durch das Tal für Werte zwischen den Abtastpunkten.
        let a = normalized[lag - 1], b = normalized[lag], c = normalized[lag + 1]
        let denominator = a - 2 * b + c
        let shift = denominator != 0 ? Double((a - c) / (2 * denominator)) : 0
        return sampleRate / (Double(lag) + max(-1, min(1, shift)))
    }

    public static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    /// Wörter pro Minute aus Zeitpunkten, an denen die Spracherkennung neue Wörter geliefert hat
    /// (`words` = Summe bis dahin). Längere Pausen zählen nur mit `maxGap`, damit ein Innehalten zwischen
    /// zwei Sätzen das Tempo nicht in den Keller zieht. Ohne genug Wörter nil.
    /// Hält eine Anzeige ruhig: Der angezeigte Wert bleibt, bis der gemessene mindestens `threshold` davon
    /// abweicht, und wird dann auf ein Vielfaches von `rounding` gerundet. Ohne Messwert bleibt der alte stehen.
    public static func steady(_ value: Double?, shown: Double?, threshold: Double, rounding: Double = 1) -> Double? {
        guard let value else { return shown }
        if let shown, abs(value - shown) < threshold { return shown }
        return (value / rounding).rounded() * rounding
    }

    /// Lautstärken werden in Viertel-dB gezählt: Schlüssel mal `loudnessStep` ergibt dBFS.
    public static let loudnessStep = 0.25

    /// Median einer Häufigkeitstabelle (Schlüssel mal `step` ist der Wert), nil ohne Messungen.
    public static func median(of counts: [Int: Int], step: Double = 1) -> Double? {
        let total = counts.values.reduce(0, +)
        var seen = 0
        for (key, n) in counts.sorted(by: { $0.key < $1.key }) {
            seen += n
            if seen * 2 >= total { return Double(key) * step }
        }
        return nil
    }

    /// Ziel für die Lautstärke: die eigene übliche, also der Median aller Messungen, ±`spread` dB. Erst ab
    /// `minCount` Messungen, vorher nil. Ein absoluter Wert hinge vom Mikrofon und vom Abstand ab, nicht von der Stimme.
    public static func loudnessTarget(_ counts: [Int: Int], spread: Double = 3, minCount: Int = 20) -> ClosedRange<Double>? {
        guard counts.values.reduce(0, +) >= minCount, let center = median(of: counts, step: loudnessStep) else { return nil }
        return center - spread...center + spread
    }

    /// -1 unter dem Bereich, 0 darin, 1 darüber.
    public static func side(of value: Double, in range: ClosedRange<Double>) -> Int {
        value > range.upperBound ? 1 : value < range.lowerBound ? -1 : 0
    }

    public static func wordsPerMinute(_ events: [(time: Double, words: Int)], maxGap: Double = 1.2,
                                      minWords: Int = 6, minDuration: Double = 4) -> Double? {
        guard let first = events.first, let last = events.last else { return nil }
        let words = last.words - first.words
        var duration = 0.0
        for (a, b) in zip(events, events.dropFirst()) { duration += min(b.time - a.time, maxGap) }
        guard words >= minWords, duration >= minDuration else { return nil }
        return Double(words) / duration * 60
    }
}

/// Ein Zustand, der erst wechselt, wenn der neue mehrmals hintereinander gemeldet wurde. Hält einen Hinweis
/// ruhig, wenn der Wert an einer Grenze pendelt.
public struct Settled<Value: Equatable> {
    public private(set) var value: Value
    private var candidate: Value
    private var count = 0
    private let needed: Int

    public init(_ value: Value, needed: Int) {
        self.value = value
        candidate = value
        self.needed = needed
    }

    public mutating func update(_ next: Value) {
        guard next != value else { count = 0; return }
        count = next == candidate ? count + 1 : 1
        candidate = next
        if count >= needed {
            value = next
            count = 0
        }
    }
}
