import SwiftUI
import LecternCore

/// Fällt auf, ohne zu alarmieren: Der Wert liegt außerhalb des Ziels.
/// Bernstein; auf Weiß dunkler, damit die Schrift lesbar bleibt (Kontrast über 4,5:1).
let meterWarning = Palette.adaptive(dark: (0.96, 0.72, 0.32), light: (0.65, 0.37, 0))

/// Die gemessenen Werte und das Ziel, gegen das sie bewertet werden.
struct VoiceReading {
    var pitch: Double?
    var tempo: Double?
    var range: VoiceRange
    var pitchCounts: [Int: Int] = [:]
    var tempoCounts: [Int: Int] = [:]
    /// Unter (-1), im (0) oder über (1) dem Ziel, verzögert, damit der Hinweis nicht flackert.
    var pitchSide = 0
    var tempoSide = 0
    var loudness: Double?
    var loudnessCenter: Double?
    var loudnessTarget: ClosedRange<Double>?
    var loudnessCounts: [Int: Int] = [:]
    var loudnessSide = 0

    static let tempoScale: ClosedRange<Double> = 60...200
    /// Etwa ±11 dB um die eigene übliche Lautstärke, damit man auch kleine Änderungen sieht. Eine Säule sind genau
    /// 0,75 dB, also drei gezählte Viertel-dB; so bleiben die Säulen gleichmäßig.
    var loudnessScale: ClosedRange<Double> {
        let center = loudnessCenter ?? -40, half = Double(MeterRow.bins) * 0.75 / 2
        return center - half...center + half
    }

    /// Etwa eine halbe Oktave unter und über dem Ziel, damit das Ziel in der Mitte liegt.
    var pitchScale: ClosedRange<Double> { range.range.lowerBound / 1.5...range.range.upperBound * 1.5 }

    var tempoHint: String? { tempoSide > 0 ? "zu schnell" : tempoSide < 0 ? "zu langsam" : nil }
    var pitchHint: String? { pitchSide > 0 ? "zu hoch" : pitchSide < 0 ? "zu tief" : nil }
    var loudnessHint: String? { loudnessSide > 0 ? "zu laut" : loudnessSide < 0 ? "zu leise" : nil }
    /// Mit echtem Minuszeichen.
    var loudnessLabel: String? { loudness.map { "\(Int($0))".replacingOccurrences(of: "-", with: "\u{2212}") + " dB" } }
}

/// Tempo, Tonhöhe und Lautstärke untereinander, je eine liegende Zeile. Liest das Modell selbst, damit bei jeder Messung nur
/// diese Zeilen neu gezeichnet werden.
struct VoiceMeters: View {
    static let width = 232.0
    @Environment(PrompterModel.self) private var model

    var body: some View {
        let reading = VoiceReading(pitch: model.pitch, tempo: model.wordsPerMinute, range: model.voiceRange,
                                   pitchCounts: model.pitchCounts, tempoCounts: model.tempoCounts,
                                   pitchSide: model.pitchSide.value, tempoSide: model.tempoSide.value,
                                   loudness: model.loudness, loudnessCenter: model.loudnessCenter,
                                   loudnessTarget: model.loudnessTarget,
                                   loudnessCounts: model.loudnessCounts, loudnessSide: model.loudnessSide.value)
        VStack(alignment: .leading, spacing: 20) {
            MeterRow(title: "Tempo", hint: reading.tempoHint, scale: VoiceReading.tempoScale, target: Voice.calmTempo,
                     value: reading.tempo, counts: reading.tempoCounts, label: reading.tempo.map { "\(Int($0)) W/min" })
            MeterRow(title: "Tonhöhe", hint: reading.pitchHint, scale: reading.pitchScale, logarithmic: true,
                     target: reading.range.range, value: reading.pitch, counts: reading.pitchCounts,
                     label: reading.pitch.map { "\(Int($0)) Hz" })
            // In der Mitte steht die eigene übliche Lautstärke im Projekt: lauter wandert der Punkt nach rechts,
            // leiser nach links. Das Ziel erscheint nach etwa zehn Sekunden Sprechen.
            MeterRow(title: "Lautstärke", hint: reading.loudnessTarget == nil ? nil : reading.loudnessHint,
                     scale: reading.loudnessScale, target: reading.loudnessTarget, value: reading.loudness,
                     counts: reading.loudnessCounts, countStep: Voice.loudnessStep, label: reading.loudnessLabel)
        }
        .frame(width: Self.width, alignment: .leading)
    }
}

/// Eine Zeile: oben Name und Zahl an festem Platz, darunter eine liegende Spur. Das Ziel ist darin heller, der
/// aktuelle Wert ein Punkt. Graue Säulen über der Spur zeigen, wo der Wert seit dem Start lag: je höher, desto öfter.
/// Tonhöhe logarithmisch, wie man sie hört.
struct MeterRow: View {
    static let bins = 29
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let hint: String?
    let scale: ClosedRange<Double>
    var logarithmic = false
    /// nil: noch kein Ziel, die Spur bleibt einheitlich.
    let target: ClosedRange<Double>?
    let value: Double?
    let counts: [Int: Int]
    /// Schlüssel in `counts` mal `countStep` ergibt den Wert.
    var countStep = 1.0
    let label: String?

    /// Lage auf der Spur, 0 links bis 1 rechts; Werte außerhalb der Skala liegen am Rand.
    private func fraction(_ v: Double) -> Double {
        let f: (Double) -> Double = logarithmic ? { Foundation.log($0) } : { $0 }
        let clamped = min(max(v, scale.lowerBound), scale.upperBound)
        return (f(clamped) - f(scale.lowerBound)) / (f(scale.upperBound) - f(scale.lowerBound))
    }

    /// Anteil je Abschnitt, leicht geglättet und bezogen auf den häufigsten.
    private var heat: [Double] {
        var bins = [Double](repeating: 0, count: Self.bins)
        for (v, n) in counts { bins[min(Self.bins - 1, Int(fraction(Double(v) * countStep) * Double(Self.bins)))] += Double(n) }
        let kernel = [1.0, 2, 1]
        let smooth = bins.indices.map { i in
            kernel.indices.reduce(0) { sum, k in bins.indices.contains(i + k - 1) ? sum + bins[i + k - 1] * kernel[k] : sum }
        }
        let most = smooth.max() ?? 0
        return most > 0 ? smooth.map { $0 / most } : smooth
    }

    var body: some View {
        let width = VoiceMeters.width, gap = 2.0, tallest = 18.0
        let bar = (width - gap * Double(Self.bins - 1)) / Double(Self.bins)
        let outside = hint != nil
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).foregroundStyle(Palette.label)
                Spacer(minLength: 0)
                if let hint { Text(hint).foregroundStyle(meterWarning) }
                Text(label ?? "–")
                    .monospacedDigit()
                    .foregroundStyle(outside ? meterWarning : value == nil ? Palette.label : Palette.text)
            }
            .font(.system(size: 13))
            ZStack(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: gap) {
                    ForEach(Array(heat.enumerated()), id: \.offset) { _, share in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Palette.label.opacity(0.55))
                            .frame(width: bar, height: tallest * share)
                            // Unter anderthalb Punkten sähe eine Säule wie ein Strich aus.
                            .opacity(tallest * share < 1.5 ? 0 : 1)
                    }
                }
                .offset(y: -10)
                Capsule().fill(Palette.text.opacity(0.12)).frame(width: width, height: 4)
                if let target {
                    Capsule().fill(Palette.text.opacity(0.45))
                        .frame(width: (fraction(target.upperBound) - fraction(target.lowerBound)) * width, height: 4)
                        .offset(x: fraction(target.lowerBound) * width)
                }
                if let value {
                    Circle()
                        .fill(outside ? meterWarning : Palette.text)
                        .overlay(Circle().stroke(Palette.background, lineWidth: 2))
                        .frame(width: 12, height: 12)
                        .offset(x: fraction(value) * width - 6, y: 4)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: value)
                }
            }
            .frame(width: width, height: 30, alignment: .bottomLeading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(label ?? "noch kein Wert"), \(hint ?? "im Ziel")")
    }
}
