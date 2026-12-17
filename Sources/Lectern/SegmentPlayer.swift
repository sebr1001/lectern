import AVFoundation

/// Spielt zum aktuellen Satz sein Stück Video, stumm. Beim Vorlesen läuft es ab dem Beginn des Satzes und hält an
/// seinem Ende an, bis der nächste Satz dran ist; so läuft es nie voraus. Liest man in den nächsten Satz desselben
/// Stücks hinein, läuft es einfach weiter, statt zurückzuspringen.
@MainActor
final class SegmentPlayer {
    let player = AVPlayer()
    private var url: URL?
    private var end = 0.0
    private var observer: Any?

    init() {
        player.isMuted = true
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.player.rate > 0, time.seconds >= self.end else { return }
                self.player.pause()
            }
        }
    }

    /// `clip`: Datei und Bereich des Satzes, nil ohne Video. `playing`: ob gerade vorgelesen wird.
    func show(_ clip: (url: URL, range: ClosedRange<Double>)?, playing: Bool) {
        guard let clip else {
            player.pause()
            player.replaceCurrentItem(with: nil)
            url = nil
            return
        }
        let now = player.currentTime().seconds
        if clip.url != url {
            player.replaceCurrentItem(with: AVPlayerItem(url: clip.url))
            url = clip.url
            seek(clip.range.lowerBound)
        } else if !playing || !(clip.range.lowerBound - 1...clip.range.upperBound).contains(now) {
            // Bis eine Sekunde vor dem Satz gilt als „schon da“: Wer etwas schneller liest, sieht keinen Sprung.
            seek(clip.range.lowerBound)
        }
        end = clip.range.upperBound
        if playing { player.play() } else { player.pause() }
    }

    private func seek(_ seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}
