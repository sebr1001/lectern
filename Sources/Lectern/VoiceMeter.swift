import AVFoundation
import LecternCore

/// Misst fortlaufend Tonhöhe und Lautstärke der Stimme aus den Mikrofonpuffern. Läuft auf der Audio-Queue und
/// meldet zweimal pro Sekunde auf dem Hauptthread den Median der Tonhöhe der letzten fünf Sekunden und den
/// Median des Pegels der letzten drei Sekunden. Beide zählen nur, solange gesprochen wird.
final class VoiceMeter {
    /// Hz, oder nil, wenn zuletzt kaum gesprochen wurde.
    var onPitch: ((Double?) -> Void)?
    /// Pegel in dBFS (RMS über 64 ms), oder nil, wenn zuletzt kaum gesprochen wurde.
    var onLevel: ((Double?) -> Void)?

    private let frame = 1024          // 64 ms bei 16 kHz, reicht für zwei Perioden von 60 Hz
    private let hop = 320             // alle 20 ms ein Wert
    private var samples: [Float] = []
    private var rate = 16_000.0
    private var clock = 0.0
    private var sinceHop = 0
    private var lastReport = 0.0
    private var pitches: [(time: Double, hz: Double)] = []
    private var levels: [(time: Double, db: Double)] = []

    /// Audio-Queue. Erwartet 16-Bit-Mono, wie der Recorder es liefert.
    func append(_ buffer: CMSampleBuffer) {
        guard let format = CMSampleBufferGetFormatDescription(buffer),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              description.mBitsPerChannel == 16, description.mChannelsPerFrame == 1,
              let block = CMSampleBufferGetDataBuffer(buffer) else { return }
        var raw = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
        guard !raw.isEmpty,
              CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: raw.count * 2, destination: &raw) == noErr
        else { return }

        // Auf etwa 16 kHz herunter (Mittel über `factor` Werte); für die Stimmlage reicht das.
        let factor = max(1, Int(description.mSampleRate / 16_000))
        rate = description.mSampleRate / Double(factor)
        var i = 0
        while i + factor <= raw.count {
            var sum: Int32 = 0
            for k in 0..<factor { sum += Int32(raw[i + k]) }
            samples.append(Float(sum) / Float(factor) / 32768)
            i += factor
            sinceHop += 1
            if sinceHop >= hop {
                sinceHop = 0
                analyze()
            }
        }
        if samples.count > frame * 2 { samples.removeFirst(samples.count - frame) }
        clock += Double(raw.count) / description.mSampleRate
        if clock - lastReport >= 0.5 {
            lastReport = clock
            report()
        }
    }

    private func analyze() {
        guard samples.count >= frame else { return }
        let window = Array(samples.suffix(frame))
        let power = window.reduce(0) { $0 + $1 * $1 } / Float(window.count)
        // Pegel ab -55 dBFS. In den Rohaufnahmen vom 13.12.2026 lag der Raum bei -82 bis -66 dBFS, die Stimme bei
        // -58 bis -32, meist -50 bis -40; die frühere Schwelle von -42 dB ließ nur ein Fünftel davon zählen.
        // shortcut: feste Schwelle, an einem Mikrofon gemessen. Zeigt ein lauterer Raum in Sprechpausen Werte,
        // die Schwelle relativ zum Grundrauschen setzen (etwa 25 dB darüber).
        guard power > 3.2e-6 else { return }
        levels.append((clock, 10 * Double(log10(power))))
        // Tonhöhe weiter erst ab etwa -42 dBFS, wie bisher eingestellt.
        guard power > 0.008 * 0.008, let hz = Voice.pitch(window, sampleRate: rate) else { return }
        pitches.append((clock, hz))
    }

    private func report() {
        // Fünf Sekunden, etwa ein Satz: Die Satzmelodie mittelt sich heraus, die Stimmlage bleibt.
        pitches.removeAll { $0.time < clock - 5 }
        let value = pitches.count >= 8 ? Voice.median(pitches.map(\.hz)) : nil
        // Drei Sekunden: Ein Satz, der lauter oder leiser wird, zeigt sich noch, während man ihn spricht.
        levels.removeAll { $0.time < clock - 3 }
        let level = levels.count >= 25 ? Voice.median(levels.map(\.db)) : nil
        DispatchQueue.main.async {
            self.onPitch?(value)
            self.onLevel?(level)
        }
    }
}
