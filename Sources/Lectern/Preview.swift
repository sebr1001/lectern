import AVFoundation
import SwiftUI

/// Das ganze Video zur Ansicht: oben die Präsentation, unten die Aufnahme, Satz für Satz hintereinander. Die
/// Präsentation jedes Satzes wird so gedehnt, dass sie genauso lang ist wie die Aufnahme dieses Satzes. Nichts wird
/// neu kodiert; AVFoundation setzt die Bilder beim Abspielen zusammen.
enum PreviewVideo {
    typealias Clip = (url: URL, range: ClosedRange<Double>)

    /// `split` ist die Höhe im Bild, ab der die Aufnahme liegt; ohne Präsentation 0.
    @MainActor static func item(_ lines: [(take: Clip, slide: Clip?)]) async throws -> (item: AVPlayerItem, size: CGSize, split: Double) {
        // Gleiche Zeitrechnung wie Recorder.composition, damit jeder Satz oben und unten an derselben Stelle beginnt.
        func span(_ clip: Clip) -> CMTimeRange {
            CMTimeRange(start: CMTime(seconds: clip.range.lowerBound, preferredTimescale: 48_000),
                        end: CMTime(seconds: clip.range.upperBound, preferredTimescale: 48_000))
        }
        let composition = try await Recorder.composition(lines.map(\.take))
        guard let camera = composition.tracks(withMediaType: .video).first,
              let slides = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw RecorderError.cannotWrite }

        var cursor = CMTime.zero
        var slideSize: CGSize?
        // Eine Spur hält ihre Datei nicht fest; ohne diese Liste scheitert das Einsetzen.
        var assets: [URL: AVURLAsset] = [:]
        for line in lines {
            let length = span(line.take).duration
            if let slide = line.slide {
                let asset = assets[slide.url] ?? AVURLAsset(url: slide.url)
                assets[slide.url] = asset
                guard let track = try await asset.loadTracks(withMediaType: .video).first else { cursor = cursor + length; continue }
                let available = span(slide).intersection(try await track.load(.timeRange))
                if available.duration > .zero {
                    try slides.insertTimeRange(available, of: track, at: cursor)
                    slides.scaleTimeRange(CMTimeRange(start: cursor, duration: available.duration), toDuration: length)
                    if slideSize == nil { slideSize = try await track.load(.naturalSize) }
                }
            }
            cursor = cursor + length
        }
        withExtendedLifetime(assets) {}
        if slideSize == nil { composition.removeTrack(slides) }

        // Beide auf dieselbe Breite, die Präsentation oben, die Aufnahme darunter.
        let cameraAsset = AVURLAsset(url: lines[0].take.url)
        let cameraSize = try await cameraAsset.loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? CGSize(width: 1920, height: 1080)
        withExtendedLifetime(cameraAsset) {}
        let top = slideSize ?? CGSize(width: 1920, height: 1080)
        let width = top.width
        let topHeight = slideSize == nil ? 0 : (top.height * width / top.width).rounded()
        let bottomHeight = (cameraSize.height * width / cameraSize.width).rounded()

        var upper = AVVideoCompositionLayerInstruction.Configuration(assetTrack: slides)
        upper.setTransform(CGAffineTransform(scaleX: width / top.width, y: width / top.width), at: .zero)
        var lower = AVVideoCompositionLayerInstruction.Configuration(assetTrack: camera)
        lower.setTransform(CGAffineTransform(scaleX: width / cameraSize.width, y: width / cameraSize.width)
            .concatenating(CGAffineTransform(translationX: 0, y: topHeight)), at: .zero)
        let instruction = AVVideoCompositionInstruction(configuration: .init(
            layerInstructions: (slideSize == nil ? [] : [AVVideoCompositionLayerInstruction(configuration: upper)])
                + [AVVideoCompositionLayerInstruction(configuration: lower)],
            timeRange: CMTimeRange(start: .zero, duration: composition.duration)))
        let size = CGSize(width: width, height: topHeight + bottomHeight)
        let video = AVVideoComposition(configuration: .init(frameDuration: CMTime(value: 1, timescale: 30), instructions: [instruction],
                                                            renderSize: size))

        let item = AVPlayerItem(asset: composition)
        item.videoComposition = video
        return (item, size, topHeight)
    }
}

/// Ein Ausschnitt des Wiedergabevideos: `part` in Bildpunkten von oben links, so groß, wie ins Feld passt.
/// Präsentationsfeld und Kamerafeld hängen am selben Player.
struct PlaybackPart: NSViewRepresentable {
    let player: AVPlayer
    let size: CGSize
    let part: CGRect

    func makeNSView(context: Context) -> PartView { PartView() }
    func updateNSView(_ view: PartView, context: Context) { view.show(player, size: size, part: part) }

    final class PartView: NSView {
        private let playerLayer = AVPlayerLayer()
        private var size = CGSize.zero
        private var part = CGRect.zero

        init() {
            super.init(frame: .zero)
            let layer = CALayer()
            layer.backgroundColor = NSColor.black.cgColor
            layer.masksToBounds = true
            layer.addSublayer(playerLayer)
            self.layer = layer
            wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }

        func show(_ player: AVPlayer, size: CGSize, part: CGRect) {
            if playerLayer.player !== player { playerLayer.player = player }
            (self.size, self.part) = (size, part)
            place()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            place()
        }

        private func place() {
            guard part.width > 0, part.height > 0 else { return }
            let scale = min(bounds.width / part.width, bounds.height / part.height)
            // Die Ebene zählt y von unten, das Bild von oben.
            let top = bounds.midY + part.midY * scale
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = CGRect(x: bounds.midX - part.midX * scale, y: top - size.height * scale,
                                       width: size.width * scale, height: size.height * scale)
            CATransaction.commit()
        }
    }
}
