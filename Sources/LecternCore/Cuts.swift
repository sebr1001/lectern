import Foundation

/// Schnittstellen für „Nochmal“ und „Zurück“. Zeiten in Sekunden ab Beginn der Aufnahme.
public enum Cuts {
    /// Lautstärke eines kurzen Tonstücks.
    public struct Level: Equatable, Sendable {
        public var time: Double
        public var duration: Double
        public var db: Double

        public init(time: Double, duration: Double, db: Double) {
            self.time = time
            self.duration = duration
            self.db = db
        }
    }

    /// Die Mitte der letzten Sprechpause vor `t` (höchstens `window` Sekunden zurück). Dort beginnt eine Zeile,
    /// auch wenn die App erst ein, zwei Wörter später weitergeblättert hat. Ohne Pause bleibt es bei `t`.
    public static func quietPoint(in levels: [Level], before t: Double, window: Double = 2.5,
                                  minPause: Double = 0.15, drop: Double = 18) -> Double {
        let recent = levels.filter { $0.time >= t - window && $0.time <= t }
        guard let loudest = recent.map(\.db).max() else { return t }
        let threshold = loudest - drop
        var runEnd: Double?
        var runStart = t
        for level in recent.reversed() {
            if level.db < threshold {
                if runEnd == nil { runEnd = level.time + level.duration }
                runStart = level.time
            } else if let end = runEnd {
                if end - runStart >= minPause { return (runStart + end) / 2 }
                runEnd = nil
            }
        }
        if let end = runEnd, end - runStart >= minPause { return (runStart + end) / 2 }
        return t
    }

    /// Wann nach `t` das Sprechen anfängt (mit etwas Luft davor). Nach einem Sprung oder „Nochmal“ fällt so
    /// die Stille weg, bis man zu lesen beginnt. Ohne erkennbares Sprechen bleibt es bei `t`.
    public static func speechStart(in levels: [Level], after t: Double, until end: Double,
                                   drop: Double = 18, lead: Double = 0.25) -> Double {
        let span = levels.filter { $0.time >= t && $0.time <= end }
        guard let loudest = span.map(\.db).max(), let first = span.first(where: { $0.db >= loudest - drop }) else { return t }
        return max(t, first.time - lead)
    }

    /// Die Mitte der längsten Sprechpause zwischen `from` und `to`, nil ohne Pause. Vor einem neuen Anlauf hält man
    /// inne; zwischen den ersten Wörtern sind die Pausen kürzer.
    public static func longestPause(in levels: [Level], from: Double, to: Double,
                                    minPause: Double = 0.15, drop: Double = 18) -> Double? {
        let span = levels.filter { $0.time >= from && $0.time <= to }
        guard let loudest = span.map(\.db).max() else { return nil }
        var best: ClosedRange<Double>?
        var run: ClosedRange<Double>?
        // Der letzte, laute Wert schließt eine Pause ab, die bis `to` reicht.
        for level in span + [Level(time: to, duration: 0, db: loudest)] {
            if level.db < loudest - drop {
                run = (run?.lowerBound ?? level.time)...(level.time + level.duration)
                continue
            }
            if let pause = run, pause.upperBound - pause.lowerBound >= max(minPause, best.map { $0.upperBound - $0.lowerBound } ?? 0) {
                best = pause
            }
            run = nil
        }
        return best.map { ($0.lowerBound + $0.upperBound) / 2 }
    }

    /// Ein Stück Aufnahme: welche Datei und welcher Zeitbereich darin.
    public struct Part: Equatable, Sendable {
        public var source: Int
        public var range: ClosedRange<Double>

        public init(source: Int, range: ClosedRange<Double>) {
            self.source = source
            self.range = range
        }
    }

    /// Fasst Stücke zusammen, die in derselben Datei direkt aneinander anschließen. Dort entsteht kein Schnitt.
    public static func join(_ parts: [Part], tolerance: Double = 0.05) -> [Part] {
        var result: [Part] = []
        for part in parts {
            if let last = result.last, last.source == part.source,
               abs(part.range.lowerBound - last.range.upperBound) <= tolerance {
                result[result.count - 1].range = last.range.lowerBound...part.range.upperBound
            } else {
                result.append(part)
            }
        }
        return result
    }
}
