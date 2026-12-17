import AppKit
import AVFoundation
import LecternCore
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// Was hinter der Person zu sehen ist. Alles außer „Original“ stellt die Person mit Apples Vision frei.
enum Background: String, CaseIterable, Identifiable {
    case original, black, green, transparent
    var id: Self { self }

    var title: String {
        switch self {
        case .original: "Original"
        case .black: "Schwarz"
        case .green: "Grün (Greenscreen)"
        case .transparent: "Transparent (HEVC mit Alpha)"
        }
    }
}

/// Kamera und Mikrofon. Nimmt ein einziges durchgehendes Video auf. Jedes Kamerabild läuft durch dieselbe
/// Verarbeitung (Freistellen oder unverändert) und geht in die Vorschau und, während der Aufnahme, in die Datei.
final class Recorder: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    /// Zeigt die verarbeiteten Bilder, also genau das, was aufgenommen wird.
    let previewLayer = CALayer()
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()
    private let sessionQueue = DispatchQueue(label: "Lectern.session")
    /// Bild und Ton laufen getrennt, damit langsames Freistellen den Ton nie aufhält.
    private let videoQueue = DispatchQueue(label: "Lectern.video")
    private let audioQueue = DispatchQueue(label: "Lectern.audio")

    /// Mikrofonpuffer für die Spracherkennung (Audio-Queue).
    var onAudio: ((CMSampleBuffer) -> Void)?
    /// Fehler beim Aufnehmen (Hauptthread).
    var onError: ((String) -> Void)?

    // Nur auf der Video-Queue:
    private var background = Background.original
    private var pendingURL: URL?
    private var reportedFailure = false
    // Nur auf der Audio-Queue:
    private var audioBacklog: [CMSampleBuffer] = []
    private var nextAudioTime: CMTime?
    // Von beiden Queues und dem Hauptthread, deshalb hinter `lock`:
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var startTime: CMTime?
    private var levels: [Cuts.Level] = []
    private let segmentation: VNGeneratePersonSegmentationRequest = {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return request
    }()
    private let sequence = VNSequenceRequestHandler()
    private let context = CIContext()
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero

    override init() {
        super.init()
        previewLayer.contentsGravity = .resizeAspectFill
        previewLayer.backgroundColor = NSColor(white: 0.14, alpha: 1).cgColor
        previewLayer.masksToBounds = true
    }

    // MARK: Geräte

    static var cameras: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices
    }

    static var microphones: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio, position: .unspecified
        ).devices
    }

    /// Fragt nach Kamera- und Mikrofonzugriff und startet die Vorschau. Gibt eine Meldung zurück, wenn etwas fehlt.
    func start(cameraID: String?, microphoneID: String?) async -> String? {
        let camOK = await AVCaptureDevice.requestAccess(for: .video)
        let micOK = await AVCaptureDevice.requestAccess(for: .audio)
        configure(cameraID: cameraID, microphoneID: microphoneID, useCamera: camOK, useMic: micOK)
        switch (camOK, micOK) {
        case (true, true): return nil
        case (false, true): return "Kein Kamerazugriff. In Systemeinstellungen > Datenschutz & Sicherheit > Kamera erlauben."
        case (true, false): return "Kein Mikrofonzugriff. In Systemeinstellungen > Datenschutz & Sicherheit > Mikrofon erlauben."
        case (false, false): return "Kein Zugriff auf Kamera und Mikrofon. In Systemeinstellungen > Datenschutz & Sicherheit erlauben."
        }
    }

    func configure(cameraID: String?, microphoneID: String?, useCamera: Bool = true, useMic: Bool = true) {
        sessionQueue.async { [self] in
            session.beginConfiguration()
            defer {
                session.commitConfiguration()
                if !session.isRunning { session.startRunning() }
            }
            session.sessionPreset = .high
            session.inputs.forEach(session.removeInput)

            let camera = useCamera ? (Self.cameras.first { $0.uniqueID == cameraID } ?? AVCaptureDevice.default(for: .video)) : nil
            let mic = useMic ? (Self.microphones.first { $0.uniqueID == microphoneID } ?? AVCaptureDevice.default(for: .audio)) : nil
            for device in [camera, mic].compactMap({ $0 }) {
                if let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                    session.addInput(input)
                }
            }

            if session.outputs.isEmpty {
                videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                videoOut.alwaysDiscardsLateVideoFrames = true
                videoOut.setSampleBufferDelegate(self, queue: videoQueue)
                if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
                // Mono-PCM: gut genug für Sprache, und die Spracherkennung nimmt es direkt an.
                audioOut.audioSettings = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ]
                audioOut.setSampleBufferDelegate(self, queue: audioQueue)
                if session.canAddOutput(audioOut) { session.addOutput(audioOut) }
            }
        }
    }

    func setBackground(_ value: Background) {
        videoQueue.async { self.background = value }
    }

    // MARK: Bilder und Ton

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOut { process(video: sampleBuffer) } else { process(audio: sampleBuffer) }
    }

    /// Audio-Queue. Ton wird nie verworfen: Ist die Datei gerade nicht bereit, wartet er in `audioBacklog`.
    /// Fehlt Ton (vom System verworfen), wird die Lücke mit Stille gefüllt, damit Bild und Ton synchron bleiben.
    func process(audio sampleBuffer: CMSampleBuffer) {
        onAudio?(sampleBuffer)
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let duration = CMSampleBufferGetDuration(sampleBuffer)
        if let db = Self.loudness(sampleBuffer) {
            lock.withLock {
                levels.append(Cuts.Level(time: time.seconds, duration: duration.seconds, db: db))
                // Etwa zehn Minuten, damit auch nach einer langen Pause vor einem Satz die Stille gefunden wird.
                if levels.count > 30_000 { levels.removeFirst(levels.count - 25_000) }
            }
        }

        let target = lock.withLock { writer?.status == .writing ? (audioInput, startTime) : (nil, nil) }
        guard let input = target.0, let start = target.1 else {
            audioBacklog = []
            nextAudioTime = nil
            return
        }
        let expected = nextAudioTime ?? start
        if (time - expected).seconds > 0.01, let silence = Self.silence(like: sampleBuffer, from: expected, to: time) {
            audioBacklog.append(silence)
        }
        audioBacklog.append(sampleBuffer)
        nextAudioTime = time + duration
        while let first = audioBacklog.first, input.isReadyForMoreMediaData {
            input.append(first)
            audioBacklog.removeFirst()
        }
    }

    /// Video-Queue.
    func process(video sampleBuffer: CMSampleBuffer) {
        guard let camera = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let frame = background == .original ? camera : (cutOut(camera) ?? camera)

        let surface = CVPixelBufferGetIOSurface(frame)?.takeUnretainedValue()
        DispatchQueue.main.async { self.previewLayer.contents = surface }

        if let url = pendingURL {
            pendingURL = nil
            startWriter(url, width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame), at: time)
        }
        let (adaptor, status, error) = lock.withLock { (self.adaptor, writer?.status, writer?.error) }
        if let adaptor, status == .writing, adaptor.assetWriterInput.isReadyForMoreMediaData {
            adaptor.append(frame, withPresentationTime: time)
        }
        if status == .failed, !reportedFailure {
            reportedFailure = true
            report("Aufnahme fehlgeschlagen: \(error?.localizedDescription ?? "unbekannter Fehler")")
        }
    }

    /// Person freistellen und vor Schwarz, Grün oder nichts setzen.
    private func cutOut(_ camera: CVPixelBuffer) -> CVPixelBuffer? {
        guard (try? sequence.perform([segmentation], on: camera)) != nil,
              let mask = segmentation.results?.first?.pixelBuffer else { return nil }
        let image = CIImage(cvPixelBuffer: camera)
        let extent = image.extent
        var maskImage = CIImage(cvPixelBuffer: mask)
        maskImage = maskImage.transformed(by: CGAffineTransform(
            scaleX: extent.width / maskImage.extent.width, y: extent.height / maskImage.extent.height))

        let blend = CIFilter.blendWithMask()
        blend.inputImage = image
        blend.maskImage = maskImage
        switch background {
        case .black: blend.backgroundImage = CIImage(color: .black).cropped(to: extent)
        case .green: blend.backgroundImage = CIImage(color: CIColor(red: 0, green: 1, blue: 0)).cropped(to: extent)
        default: blend.backgroundImage = CIImage(color: .clear).cropped(to: extent)
        }
        guard let output = blend.outputImage, let target = makeBuffer(size: extent.size) else { return nil }
        context.render(output, to: target)
        return target
    }

    private func makeBuffer(size: CGSize) -> CVPixelBuffer? {
        if pool == nil || poolSize != size {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            poolSize = size
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    /// Lautstärke in dBFS (16-Bit-PCM).
    private static func loudness(_ sampleBuffer: CMSampleBuffer) -> Double? {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var samples = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
        guard !samples.isEmpty,
              CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: samples.count * 2, destination: &samples) == noErr
        else { return nil }
        let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)
        return 10 * log10(power / (32768.0 * 32768.0) + 1e-12)
    }

    /// Stille im Format von `sampleBuffer` für die Zeit von `start` bis `end`.
    private static func silence(like sampleBuffer: CMSampleBuffer, from start: CMTime, to end: CMTime) -> CMSampleBuffer? {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return nil }
        let frames = Int(((end - start).seconds * description.mSampleRate).rounded())
        let bytes = frames * Int(description.mBytesPerFrame)
        guard frames > 0, frames < Int(description.mSampleRate * 60), bytes > 0 else { return nil }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) == noErr
        else { return nil }
        var result: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                             sampleCount: frames, presentationTimeStamp: start,
                                                             packetDescriptions: nil, sampleBufferOut: &result)
        return result
    }

    // MARK: Aufnahme

    /// Die Aufnahme beginnt mit dem nächsten Kamerabild.
    func startRecording(to url: URL) {
        videoQueue.async { self.pendingURL = url }
    }

    /// Sekunden seit Beginn der Aufnahme, oder nil, solange sie noch nicht läuft.
    func elapsed() -> Double? {
        guard let start = lock.withLock({ startTime }) else { return nil }
        let clock = session.synchronizationClock ?? CMClockGetHostTimeClock()
        return (CMClockGetTime(clock) - start).seconds
    }

    /// Wo eine Zeile beginnt, die gerade angezeigt wurde: in der letzten Sprechpause davor.
    func lineStart() -> Double? {
        guard let now = elapsed() else { return nil }
        return max(0, Cuts.quietPoint(in: recentLevels(), before: now))
    }

    /// Wann nach `t` das Sprechen anfängt, damit nach einem Sprung die Stille davor wegfällt.
    func speechStart(after t: Double, until end: Double) -> Double {
        let levels = recentLevels()
        // Reichen die Pegel nicht bis `t` zurück, lieber nichts abschneiden.
        guard let first = levels.first, first.time <= t + 0.1 else { return t }
        return Cuts.speechStart(in: levels, after: t, until: end)
    }

    /// Ab wann vor einem Wort, das die Spracherkennung um `heard` gemeldet hat, frühestens gesprochen wurde. Das erste
    /// Wort kommt 0,5–1 s nach seinem Beginn an; gesucht wird die längste Pause in den 2,5 s davor. Ohne Pause der
    /// Anfang dieses Fensters: lieber etwas Stille zu viel als ein abgeschnittenes erstes Wort.
    func speechBound(heardAt heard: Double, after: Double) -> Double {
        let from = max(after, heard - 2.5)
        guard heard - 0.3 > from else { return after }
        return Cuts.longestPause(in: recentLevels(), from: from, to: heard - 0.3) ?? from
    }

    /// Sekunden seit Beginn der laufenden Aufnahme für eine Zeit auf der Uhr der Aufnahme, wie sie der Ton trägt.
    func recordingTime(_ clock: Double) -> Double? {
        lock.withLock { startTime.map { clock - $0.seconds } }
    }

    /// Wo ein neuer Anlauf beginnt, dessen erstes Wort laut Erkennung bei `onset` (Uhr der Aufnahme) einsetzt:
    /// in der Pause davor. Ohne Pause knapp vor dem Wort.
    func restartPoint(onset clock: Double) -> Double? {
        guard let onset = recordingTime(clock) else { return nil }
        let point = Cuts.quietPoint(in: recentLevels(), before: onset + 0.05, window: 1.5)
        return point < onset + 0.05 ? point : max(0, onset - 0.1)
    }

    /// Dasselbe, wenn nur bekannt ist, wann die Erkennung das Wort geliefert hat (`heard`, Sekunden der Aufnahme).
    /// Gemessen kommt das erste Wort eines Anlaufs 0,55 bis 0,7 s nach seinem Beginn an, spätere Wörter bis 1,1 s.
    /// Gesucht wird die längste Pause davor, aber nicht vor dem Ende des Wortes davor (`after`), falls bekannt.
    /// Ohne Pause lieber zu früh schneiden als in den neuen Anlauf hinein.
    func restartPoint(heardAt heard: Double, after: Double?) -> Double {
        let from = max(heard - 1.8, after ?? 0)
        return Cuts.longestPause(in: recentLevels(), from: from, to: heard - 0.2) ?? max(from, heard - 1.1)
    }

    /// Pegel in Sekunden seit Beginn der laufenden Aufnahme.
    private func recentLevels() -> [Cuts.Level] {
        lock.withLock {
            guard let start = startTime?.seconds else { return [] }
            return levels.map { Cuts.Level(time: $0.time - start, duration: $0.duration, db: $0.db) }
        }
    }

    /// Beendet die Aufnahme und gibt die Datei zurück.
    @discardableResult
    func finishRecording() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            videoQueue.async { [self] in
                pendingURL = nil
                let (writer, video, audio) = lock.withLock {
                    let taken = (self.writer, videoInput, audioInput)
                    self.writer = nil; videoInput = nil; audioInput = nil; adaptor = nil; startTime = nil
                    return taken
                }
                guard let writer, writer.status == .writing else {
                    continuation.resume(throwing: writer?.error ?? RecorderError.nothingRecorded)
                    return
                }
                // Auf der Audio-Queue abschließen, damit dort kein Anhängen mehr läuft.
                audioQueue.async {
                    video?.markAsFinished()
                    audio?.markAsFinished()
                    writer.finishWriting {
                        if writer.status == .completed {
                            continuation.resume(returning: writer.outputURL)
                        } else {
                            continuation.resume(throwing: writer.error ?? RecorderError.nothingRecorded)
                        }
                    }
                }
            }
        }
    }

    /// Setzt Stücke aus einer oder mehreren Aufnahmen ohne Neukodieren hintereinander und schreibt sie nach `url`.
    /// Eine vorhandene Datei wird erst ersetzt, wenn alles geklappt hat.
    static func export(_ parts: [(url: URL, range: ClosedRange<Double>)], to url: URL) async throws {
        let composition = try await composition(parts)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw RecorderError.cannotWrite
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).neu.mov")
        try? FileManager.default.removeItem(at: temporary)
        try await export.export(to: temporary, as: .mov)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
    }

    /// Die Stücke hintereinander, wie sie im Video stehen. Zum Abspielen beim Bearbeiten und für den Export.
    static func composition(_ parts: [(url: URL, range: ClosedRange<Double>)]) async throws -> AVMutableComposition {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw RecorderError.cannotWrite }
        var assets: [URL: AVURLAsset] = [:]
        var cursor = CMTime.zero
        for part in parts {
            let asset = assets[part.url] ?? AVURLAsset(url: part.url)
            assets[part.url] = asset
            let range = CMTimeRange(start: CMTime(seconds: part.range.lowerBound, preferredTimescale: 48_000),
                                    end: CMTime(seconds: part.range.upperBound, preferredTimescale: 48_000))
            // Bild und Ton getrennt einsetzen, jeweils nur, was die Spur hat. So bleiben beide an derselben Stelle.
            for (target, type) in [(video, AVMediaType.video), (audio, AVMediaType.audio)] {
                guard let track = try await asset.loadTracks(withMediaType: type).first else { continue }
                let available = range.intersection(try await track.load(.timeRange))
                guard available.duration > .zero else { continue }
                try target.insertTimeRange(available, of: track, at: cursor + (available.start - range.start))
            }
            cursor = cursor + range.duration
        }
        return composition
    }

    private func startWriter(_ url: URL, width: Int, height: Int, at time: CMTime) {
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            // Schreibt alle 2 s fertige Teile: Bei einem Absturz bleibt die Aufnahme lesbar, und die Vorschau
            // in der Zeitleiste kann Sätze abspielen, während noch aufgenommen wird.
            writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
            let transparent = background == .transparent
            let bitrate = Int(Double(width * height) * 30 * (transparent ? 0.25 : 0.15))
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: transparent ? AVVideoCodecType.hevcWithAlpha : AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    // Häufige Schlüsselbilder machen Schnitte ohne Neukodieren genau.
                    AVVideoMaxKeyFrameIntervalDurationKey: 1,
                ],
            ])
            video.expectsMediaDataInRealTime = true
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128_000,
            ])
            audio.expectsMediaDataInRealTime = true
            guard writer.canAdd(video), writer.canAdd(audio) else { throw RecorderError.cannotWrite }
            writer.add(video)
            writer.add(audio)
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
            guard writer.startWriting() else { throw writer.error ?? RecorderError.cannotWrite }
            writer.startSession(atSourceTime: time)
            lock.withLock {
                self.writer = writer
                self.videoInput = video
                self.audioInput = audio
                self.adaptor = adaptor
                self.startTime = time
            }
            reportedFailure = false
        } catch {
            report("Aufnahme konnte nicht starten: \(error.localizedDescription)")
        }
    }

    private func report(_ message: String) {
        DispatchQueue.main.async { self.onError?(message) }
    }
}

enum RecorderError: LocalizedError {
    case nothingRecorded, cannotWrite

    var errorDescription: String? {
        switch self {
        case .nothingRecorded: "Es wurde nichts aufgenommen."
        case .cannotWrite: "Die Videodatei konnte nicht angelegt werden."
        }
    }
}
