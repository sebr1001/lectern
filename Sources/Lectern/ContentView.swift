import AVFoundation
import SwiftUI
import LecternCore

/// Farben für dunkles und helles Erscheinungsbild; welches gilt, stellt man in macOS ein.
enum Palette {
    static let background = adaptive(dark: (0.09, 0.09, 0.09), light: (1, 1, 1))
    static let text = adaptive(dark: (0.93, 0.93, 0.91), light: (0.10, 0.10, 0.09))
    static let label = adaptive(dark: (0.64, 0.64, 0.62), light: (0.40, 0.40, 0.38))
    /// Fläche, die über dem Hintergrund schwebt, etwa die Karte beim Überfahren der Zeitleiste.
    static let card = adaptive(dark: (0.15, 0.15, 0.15), light: (0.96, 0.96, 0.95))

    static func adaptive(dark: (Double, Double, Double), light: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

/// Avenir Next: offene Formen, gut lesbar aus Abstand und bei großen Größen.
private func prompterFont(_ size: Double, _ weight: Font.Weight) -> Font {
    .custom("Avenir Next", size: size).weight(weight)
}

struct ContentView: View {
    @Environment(PrompterModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("textSize") private var fontSize = 34.0
    @AppStorage("largePreview") private var largePreview = false

    var body: some View {
        VStack(spacing: 0) {
            // Ohne Projekt gibt es nichts aufzunehmen; dann fehlt die Knopfleiste ganz.
            if model.current == nil {
                ProjectList()
            } else {
                prompter()
                Divider()
                ControlBar()
            }
        }
        .coordinateSpace(.named("window"))
        .background(Palette.background)
        .navigationTitle("Lectern")
        .navigationSubtitle(model.projectFolder?.lastPathComponent ?? "")
        .toolbar { Toolbar() }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            do { try model.load(url) } catch { model.status = error.localizedDescription }
            return true
        }
        .task {
            model.installKeyMonitor()
            await model.startDevices()
        }
    }

    /// Oben die aktuelle Zeile, nah an der Kamera, darunter grau die nächsten zwei. Beim Weiterblättern schiebt
    /// sich alles wie auf einem Streifen gleichmäßig nach oben, der fertige Satz läuft oben aus dem Bild, damit man
    /// ohne Pause weiterlesen kann. Der Text steht linksbündig in einer schmalen Spalte in der Mitte, damit die
    /// Augen beim Lesen wenig wandern. Die Kameravorschau steht mittig darunter.
    private func prompter() -> some View {
        GeometryReader { geo in
            // Groß nimmt den Platz, der übrig bleibt, wenn auch die längsten drei Sätze des Skripts ganz zu sehen sind.
            // So bleibt die Größe beim Weiterblättern gleich.
            // Links oben stehen Tempo und Tonhöhe. Die Spalte hält auf beiden Seiten so viel Abstand, dass sie
            // mittig bleibt und die Skalen nicht überdeckt.
            let column = min(fontSize * 20, max(260, geo.size.width - 2 * (VoiceMeters.width + 40)), geo.size.width - 80)
            // Mit Videosegmenten stehen Video und Kamera nebeneinander und teilen sich die Breite. Klein ist dann etwas
            // größer, damit man im Video etwas erkennt.
            let pair = model.hasVideos
            let large = min(geo.size.height - textRoom(column: column) - 32,
                            (pair ? (geo.size.width * 0.9 - 16) / 2 : geo.size.width * 0.9) * 9 / 16)
            let previewHeight = largePreview ? max(126, large) : min(pair ? 180 : 126, geo.size.height * (pair ? 0.3 : 0.25), large)
            // Oben läuft der Text auf der Höhe eines Zeilenabstands weich aus.
            let fade = fontSize * 0.5
            VStack(spacing: 0) {
                LineStack(spacing: fade) {
                    ForEach(rows(), id: \.line) { row in
                        line(row.line, position: row.position)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, fade)
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: fade)
                        Rectangle()
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: model.index)
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: model.browseTop)
                .frame(maxWidth: column, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(.horizontal, 40)
                .padding(.top, 24)
                // Feste Höhe: Langer Text darf die Vorschau nicht nach unten schieben.
                .frame(height: max(0, geo.size.height - previewHeight - 32), alignment: .top)
                .clipped()
                // Was nicht mehr passt, blendet unten aus, statt mitten in der Zeile abgeschnitten zu sein.
                .mask {
                    VStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
                    }
                }

                HStack(spacing: 16) {
                    if pair { segmentVideo(height: previewHeight) }
                    previewButton(height: previewHeight)
                }
                .padding(.vertical, 16)
            }
            .overlay(alignment: .topLeading) {
                if model.isRunning {
                    // Direkt links neben der Textspalte, mit etwas Abstand.
                    VoiceMeters()
                        .padding(.leading, max(16, (geo.size.width - column) / 2 - 32 - VoiceMeters.width))
                        .padding(.top, 24 + fade)
                }
            }
        }
    }

    /// Das Stück Video zum aktuellen Satz, stumm, links neben der Kamera.
    private func segmentVideo(height: Double) -> some View {
        Group {
            if let playback = model.playback {
                PlaybackPart(player: playback.player, size: playback.size,
                             part: CGRect(x: 0, y: 0, width: playback.size.width, height: playback.split))
            } else {
                SegmentView(player: model.segmentPlayer.player)
            }
        }
            .frame(width: height * 16 / 9, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                if model.segmentVideo(of: model.index) == nil {
                    Text("Zu diesem Satz gibt es kein Video.")
                        .font(.callout)
                        .foregroundStyle(Palette.label)
                        .multilineTextAlignment(.center)
                        .padding(12)
                }
            }
            .accessibilityLabel("Video zum aktuellen Satz, ohne Ton")
    }

    /// Klick auf die Vorschau schaltet zwischen klein und groß um.
    private func previewButton(height previewHeight: Double) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { largePreview.toggle() }
        } label: {
            Group {
                // In der Wiedergabe steht hier die Aufnahme.
                if let playback = model.playback {
                    PlaybackPart(player: playback.player, size: playback.size,
                                 part: CGRect(x: 0, y: playback.split, width: playback.size.width, height: playback.size.height - playback.split))
                } else {
                    CameraPreview(layer: model.recorder.previewLayer)
                }
            }
                .frame(width: previewHeight * 16 / 9, height: previewHeight)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topLeading) {
                    Image(systemName: largePreview ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .glassEffect(in: .circle)
                        .padding(6)
                }
        }
        .buttonStyle(.plain)
        .help(largePreview ? "Vorschau verkleinern" : "Vorschau vergrößern")
        .accessibilityLabel(largePreview ? "Kameravorschau verkleinern" : "Kameravorschau vergrößern")
    }

    /// Höhe, die drei aufeinanderfolgende Sätze samt Namen bei Sprecherwechsel höchstens brauchen, über das ganze Skript.
    private func textRoom(column: Double) -> Double {
        let font = NSFont(name: "AvenirNext-DemiBold", size: fontSize) ?? .systemFont(ofSize: fontSize, weight: .semibold)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = fontSize * 0.12
        let heights = model.cues.map {
            NSAttributedString(string: $0.text, attributes: [.font: font, .paragraphStyle: style])
                .boundingRect(with: CGSize(width: column, height: .greatestFiniteMagnitude),
                              options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up)
        }
        let label = (max(12, fontSize * 0.45) * 1.4).rounded(.up)
        var tallest = 0.0
        for i in heights.indices {
            let block = (i..<min(i + 3, heights.count)).map { heights[$0] + (speakerChanges(at: $0) ? label + 8 : 0) }
            tallest = max(tallest, block.reduce(0, +) + fontSize * 0.5 * Double(block.count - 1))
        }
        return 24 + fontSize * 0.5 + tallest + 28  // 28: der Streifen, in dem unten ausgeblendet wird
    }

    /// Ob mit diesem Satz eine andere Person zu sprechen beginnt. Hängt nur am Skript, nicht an der Position, damit
    /// eine Zeile beim Aufrücken ihre Höhe behält und alle Zeilen gleich weit gleiten.
    private func speakerChanges(at i: Int) -> Bool {
        i > 0 && !model.cues[i].speaker.isEmpty && model.cues[i].speaker != model.cues[i - 1].speaker
    }

    /// Welche Zeilen im Streifen stehen und an welcher Stelle (siehe `line`). Normal steht die aktuelle Zeile oben,
    /// danach die nächsten, die noch fehlen; beim Scrollen die angescrollte mit ihren Nachbarn im Skript.
    private func rows() -> [(line: Int, position: Int)] {
        if let top = model.browseTop {
            return (max(0, top - 1)...min(model.cues.count - 1, top + 3)).map { ($0, $0 - top) }
        }
        let shown = model.shownIndices
        // Der Satz davor steht außer Sicht über dem aktuellen. So schiebt sich ein fertiger Satz beim
        // Weiterlesen nach oben hinaus, statt zu verschwinden, und bei Pfeil hoch kommt er von oben zurück.
        let before = model.index > 0 && !shown.contains(model.index - 1) ? [model.index - 1] : []
        return (before + shown).enumerated().map { ($1, $0 - before.count) }
    }

    /// Eine der Zeilen; `position` 0 steht oben, -1 außer Sicht darüber, 1 und 2 darunter, 3 unsichtbar darunter.
    /// Ein Klick wirkt wie ein Klick in der Zeitleiste: den Satz wählen, in der Aufnahme ihn (neu) aufnehmen.
    private func line(_ i: Int, position: Int) -> some View {
        let cue = model.cues[i]
        let isCurrent = i == model.index
        let visible = (0...2).contains(position)
        return Button { model.select(i) } label: {
            VStack(alignment: .leading, spacing: 8) {
                // Nur wenn eine andere Person dran ist, steht ihr Name klein darüber.
                if speakerChanges(at: i) {
                    Text(cue.speaker)
                        .font(prompterFont(max(12, fontSize * 0.45), .medium))
                        .opacity(dim)
                }
                // Wie Liedtext bei Apple Music: alles grau, gesagte Wörter der aktuellen Zeile werden weiß. Alle Zeilen
                // laufen durch denselben Renderer, damit beim Aufrücken nichts flackert.
                words(cue)
                    .textRenderer(SpokenWipe(filled: filled(i), dim: dim))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: isCurrent ? model.spoken.max() : nil)
                    .font(prompterFont(fontSize, .semibold))
                    .lineSpacing(fontSize * 0.12)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Palette.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
        .accessibilityHint(model.clickHint(i))
        // Fertige Sätze sind grau wie bei Apple Music, auch der, der gerade oben hinausgeschoben wird.
        .opacity(position > 2 ? 0 : position < 0 || i < model.index ? dim : position == 2 ? 0.7 : 1)
        .layoutValue(key: IsTopLine.self, value: position == 0)
        .transition(.asymmetric(
            insertion: .opacity.combined(with: .offset(y: 30)),
            removal: .opacity.combined(with: .offset(y: -30))
        ))
    }

    /// Wie viele Wörter weiß sind. Aufgenommene Sätze sind weiß, offene grau. Läuft die Aufnahme, wird der aktuelle
    /// Satz grau und beim Sprechen Wort für Wort weiß; beim Mitlesen ohne Aufnahme zählt, was schon gelesen ist.
    private func filled(_ i: Int) -> Double {
        let count = Double(model.cues[i].words.count)
        if i == model.index, let played = model.playedWords { return played }
        if i == model.index && model.mode != .idle { return Double((model.spoken.max() ?? -1) + 1) }
        return (model.mode == .following ? i < model.index : model.isDone(i)) ? count : 0
    }

    /// Wie hell die nächste Zeile und noch nicht gesagte Wörter sind.
    /// Wie stark nicht Gesagtes zurücktritt. Auf Weiß braucht Grau mehr Deckung, um gleich gut lesbar zu sein
    /// (Kontrast etwa 4:1 in beiden Erscheinungsbildern).
    private var dim: Double { colorScheme == .dark ? 0.45 : 0.58 }

    /// Die Zeile als Text, in dem jedes Wort seine Nummer trägt, damit `SpokenWipe` es einzeln färben kann.
    private func words(_ cue: Cue) -> Text {
        cue.words.enumerated().reduce(Text(verbatim: "")) { text, item in
            let word = Text(verbatim: item.element).customAttribute(WordIndex(value: item.offset))
            return item.offset == 0 ? word : Text("\(text) \(word)")
        }
    }
}

/// Ohne offenes Projekt: die Projekte, das zuletzt bearbeitete oben, und Skript öffnen für ein neues.
private struct ProjectList: View {
    @Environment(PrompterModel.self) private var model

    var body: some View {
        VStack(spacing: 24) {
            if model.projects.isEmpty {
                ContentUnavailableView {
                    Label("Noch kein Projekt", systemImage: "text.alignleft")
                } description: {
                    Text("Eine Textdatei (.txt oder .md) öffnen oder ins Fenster ziehen. Jeder Satz wird eine Zeile. Eine Zeile mit # davor nennt die Person, die spricht.")
                        .frame(maxWidth: 440)
                } actions: {
                    openButton
                }
                .fixedSize(horizontal: false, vertical: true)
                AssistantConnect()
                    .frame(maxWidth: 440)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Projekte").font(.title2.weight(.semibold)).foregroundStyle(Palette.text)
                        Spacer()
                        openButton
                    }
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(model.projects) { project in row(project) }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    Text("Ein Projekt pro Skript, im Ordner Filme/Lectern. Darin liegen die Rohaufnahmen und das fertige Video; alles wird beim Aufnehmen laufend gespeichert.")
                        .font(.callout)
                        .foregroundStyle(Palette.label)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider().padding(.vertical, 8)
                    AssistantConnect()
                }
                .frame(maxWidth: 620)
                .padding(.vertical, 32)
            }
            // Ohne Knopfleiste stehen Meldungen hier, etwa wenn eine Datei nicht lesbar ist.
            if let status = model.status {
                Text(status)
                    .foregroundStyle(Palette.label)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            model.refreshProjects()
            model.connections.refresh()
        }
    }

    private var openButton: some View {
        Button("Skript öffnen …") { model.openPanel() }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .help("Öffnet ein Skript. Gibt es dafür schon ein Projekt, geht es dort weiter (⌘O).")
    }

    private func row(_ project: ProjectSummary) -> some View {
        Button { model.openProject(project.folder) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(project.name)
                        .font(.title3)
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(project.changed, format: .relative(presentation: .named).locale(Locale(identifier: "de_DE")))
                        .fixedSize()
                }
                Text(project.recorded == 0 ? "\(project.total) Sätze, noch nichts aufgenommen"
                     : project.recorded >= project.total ? "Alle \(project.total) Sätze aufgenommen"
                     : "\(project.recorded) von \(project.total) Sätzen aufgenommen")
                    .monospacedDigit()
            }
            .foregroundStyle(Palette.label)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(ProjectRowStyle())
        .contextMenu {
            Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([project.folder]) }
        }
        .accessibilityHint("Öffnet das Projekt")
    }
}

/// Knöpfe, die Lectern bei Claude oder Codex eintragen, und was dabei herauskam.
private struct AssistantConnect: View {
    @Environment(PrompterModel.self) private var model

    var body: some View {
        let connections = model.connections
        VStack(alignment: .leading, spacing: 12) {
            Text("Verbunden kann Claude oder Codex Projekte aus einem Sprechtext anlegen und jedem Satz die passende Stelle eines Videos zuordnen.")
                .foregroundStyle(Palette.label)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                button(.claude, help: "Trägt Lectern bei Claude Code und in der Claude-App ein")
                button(.codex, help: "Trägt Lectern bei Codex ein")
                if connections.busy != nil { ProgressView().controlSize(.small) }
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            if let message = connections.message {
                Text(message)
                    .foregroundStyle(Palette.label)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func button(_ assistant: Connections.Assistant, help: String) -> some View {
        let connections = model.connections
        let done = connections.connected.contains(assistant)
        return Button { Task { await connections.connect(assistant) } } label: {
            if done {
                Label("Mit \(assistant.rawValue) verbunden", systemImage: "checkmark")
            } else {
                Text("Mit \(assistant.rawValue) verbinden")
            }
        }
        .disabled(connections.busy != nil)
        .help(done ? "Ist eingetragen. Ein Klick prüft den Eintrag und setzt ihn neu, falls nötig." : help)
    }
}

/// Zeile der Projektliste: hell hinterlegt beim Überfahren und Drücken.
private struct ProjectRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hovered(configuration: configuration)
    }

    private struct Hovered: View {
        let configuration: Configuration
        @State private var hover = false

        var body: some View {
            configuration.label
                .background(Palette.text.opacity(configuration.isPressed ? 0.12 : hover ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8))
                .onHover { hover = $0 }
        }
    }
}

/// Abschnitte des Skripts: aufeinanderfolgende Zeilen mit derselben Überschrift.
func blocks(_ cues: [Cue]) -> [Range<Int>] {
    var result: [Range<Int>] = []
    for i in cues.indices {
        if let last = result.last, cues[last.lowerBound].section == cues[i].section {
            result[result.count - 1] = last.lowerBound..<(i + 1)
        } else {
            result.append(i..<(i + 1))
        }
    }
    return result
}

/// Name eines Abschnitts: der Teil der Überschrift nach dem Komma („nach dem Vorspann“), sonst die Überschrift,
/// außer sie ist nur der Name der gewählten Person; dann die ersten Wörter.
private func blockTitle(_ cues: [Cue], _ block: Range<Int>, person: String?) -> String {
    let section = cues[block.lowerBound].section
    let parts = section.split(separator: ",", maxSplits: 1)
    var title = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : section
    if title.isEmpty || title == person { title = cues[block.lowerBound].words.prefix(4).joined(separator: " ") + " …" }
    return title.prefix(1).uppercased() + title.dropFirst()
}

private struct ControlBar: View {
    @Environment(PrompterModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.cues.isEmpty {
                header
                Timeline().disabled(model.saving || model.finishing)
            }
            ControlRow()
                .disabled(model.cues.isEmpty || model.saving || model.finishing)
        }
        .labelStyle(.titleAndIcon)
        .controlSize(.large)
        .buttonStyle(.glass)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    /// Links der Abschnitt und der Satz darin, rechts die Zeile im ganzen Skript und die geschätzte Restzeit.
    private var header: some View {
        let cues = model.cues
        let all = blocks(cues)
        let block = all.first { $0.contains(model.index) } ?? 0..<cues.count
        let words = cues.indices.filter { !model.isDone($0) }.map { cues[$0].words.count }.reduce(0, +)
        // Etwa 130 Wörter pro Minute beim Vorlesen.
        let minutes = Int((Double(words) / 130).rounded())
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            if all.count > 1 {
                Text(blockTitle(cues, block, person: model.person)).foregroundStyle(Palette.text).lineLimit(1)
                Text("Satz \(model.index - block.lowerBound + 1) von \(block.count)").foregroundStyle(.secondary).fixedSize()
            }
            Spacer(minLength: 12)
            Text("Zeile \(model.index + 1) von \(cues.count)" + (minutes < 1 ? ", noch unter 1 Min." : ", noch etwa \(minutes) Min."))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
        }
        .font(.callout)
    }
}

/// Ein Stück pro Satz, so breit wie der Satz lang ist; zwischen Abschnitten mehr Abstand. Erledigt ist hell,
/// der aktuelle Satz hoch und weiß, was fehlt, dunkel. Darüberfahren zeigt den Satz und seine Aufnahme groß,
/// ein Klick wählt ihn, in der Aufnahme nimmt er ihn neu auf.
private struct Timeline: View {
    @Environment(PrompterModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Int?

    var body: some View {
        GeometryReader { geo in
            let layout = Layout(cues: model.cues, width: geo.size.width)
            HStack(spacing: 0) {
                ForEach(model.cues.indices, id: \.self) { i in
                    segment(i, width: layout.widths[i], gap: layout.gaps[i])
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.index)
            .overlay(alignment: .bottomLeading) {
                if let hovered, model.cues.indices.contains(hovered) {
                    // So groß, wie über der Zeitleiste Platz ist; etwa 100 pt braucht der Text unter dem Video. Mit
                    // Präsentation und Aufnahme stehen zwei Videos übereinander.
                    let room = geo.frame(in: .named("window")).minY - 18
                    let stacked = model.segmentVideo(of: hovered) != nil && model.recording(of: hovered) != nil
                    let videoHeight = stacked ? (room - 108) / 2 : room - 100
                    let cardWidth = min(620, geo.size.width, max(240, videoHeight * 16 / 9 + 24))
                    HoverCard(line: hovered, width: cardWidth)
                        .offset(x: min(max(0, layout.center(hovered) - cardWidth / 2), geo.size.width - cardWidth), y: -34)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 24)
    }

    private func segment(_ i: Int, width: Double, gap: Double) -> some View {
        let isCurrent = i == model.index
        // In der Wiedergabe füllt sich der laufende Satz von links, wie der Text darüber.
        let played = isCurrent ? model.playedWords.map { $0 / Double(max(1, model.cues[i].words.count)) } : nil
        return Button { model.select(i) } label: {
            RoundedRectangle(cornerRadius: 2)
                .fill(Palette.text.opacity(played != nil ? 0.55 : isCurrent ? 1 : model.isDone(i) ? 0.55 : 0.16))
                .overlay(alignment: .leading) {
                    if let played {
                        RoundedRectangle(cornerRadius: 2).fill(Palette.text).frame(width: max(1, width) * played)
                    }
                }
                .frame(width: max(1, width), height: isCurrent ? 14 : hovered == i ? 12 : 8)
                .frame(width: width + gap, height: 24, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = i } else if hovered == i { hovered = nil }
        }
        .accessibilityLabel("Zeile \(i + 1): \(model.cues[i].text)")
        .accessibilityValue(isCurrent ? "aktuell" : model.isDone(i) ? "erledigt" : "offen")
        .accessibilityHint(model.clickHint(i))
    }

    /// Breite pro Satz nach Wortzahl. Bei sehr vielen Sätzen werden die Lücken schmaler, damit alles passt.
    struct Layout {
        var widths: [Double] = []
        var gaps: [Double] = []

        init(cues: [Cue], width: Double) {
            guard !cues.isEmpty else { return }
            let lineGap = min(2, width * 0.15 / Double(cues.count))
            gaps = cues.indices.map { i in
                i == cues.count - 1 ? 0 : cues[i + 1].section == cues[i].section ? lineGap : lineGap * 4
            }
            let words = Double(cues.map(\.words.count).reduce(0, +))
            let unit = max(0, width - gaps.reduce(0, +)) / max(1, words)
            widths = cues.map { unit * Double($0.words.count) }
        }

        func center(_ i: Int) -> Double {
            (0..<i).reduce(0) { $0 + widths[$1] + gaps[$1] } + widths[i] / 2
        }
    }
}

/// Satz, darüber in einer Schleife das Video der Präsentation zu diesem Satz (stumm) und darunter die Aufnahme, wenn es
/// sie schon gibt. Die Aufnahme ist während des Aufnehmens ohne Ton.
private struct HoverCard: View {
    @Environment(PrompterModel.self) private var model
    let line: Int
    let width: Double

    var body: some View {
        let cue = model.cues[line]
        let take = model.recording(of: line)
        VStack(alignment: .leading, spacing: 8) {
            if let clip = model.segmentVideo(of: line) {
                // So schnell, dass beide Schleifen gleich lang sind und zusammen von vorn beginnen.
                let rate = take.map { (clip.range.upperBound - clip.range.lowerBound) / max(0.1, $0.range.upperBound - $0.range.lowerBound) } ?? 1
                TakeVideo(url: clip.url, range: clip.range, muted: true, rate: min(2, max(0.5, rate)))
                    .frame(height: (width - 24) * 9 / 16)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .accessibilityLabel("Präsentation zu diesem Satz")
            }
            if let take {
                TakeVideo(url: take.url, range: take.range, muted: model.isRunning || model.playback != nil)
                    .frame(height: (width - 24) * 9 / 16)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .accessibilityLabel("Aufnahme dieses Satzes")
            }
            Text(cue.text)
                .font(.system(size: 14))
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(model.clickHint(line))
                Spacer()
                Text("Zeile \(line + 1)").monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(Palette.label)
        }
        .padding(12)
        .frame(width: width)
        // Die Höhe ergibt sich aus dem Inhalt, nicht aus der Zeitleiste, an der die Karte hängt.
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.text.opacity(0.1)))
    }
}

/// Spielt einen Zeitbereich einer Datei in einer Schleife ab. Liest auch Dateien, die gerade noch geschrieben werden.
private struct TakeVideo: NSViewRepresentable {
    let url: URL
    let range: ClosedRange<Double>
    let muted: Bool
    var rate = 1.0

    func makeNSView(context: Context) -> PlayerView { PlayerView() }

    func updateNSView(_ view: PlayerView, context: Context) {
        view.show(url: url, range: range, muted: muted, rate: Float(rate))
    }

    static func dismantleNSView(_ view: PlayerView, coordinator: ()) { view.stop() }

    final class PlayerView: NSView {
        private let player = AVQueuePlayer()
        private var looper: AVPlayerLooper?
        private var shown: (URL, ClosedRange<Double>, Float)?

        init() {
            super.init(frame: .zero)
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspect
            layer.backgroundColor = NSColor.black.cgColor
            self.layer = layer
            wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }

        func show(url: URL, range: ClosedRange<Double>, muted: Bool, rate: Float) {
            player.isMuted = muted
            guard shown?.0 != url || shown?.1 != range || shown?.2 != rate else { return }
            shown = (url, range, rate)
            player.defaultRate = rate
            looper?.disableLooping()
            player.removeAllItems()
            let item = AVPlayerItem(asset: AVURLAsset(url: url))
            let timeRange = CMTimeRange(start: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                                        end: CMTime(seconds: range.upperBound, preferredTimescale: 600))
            looper = AVPlayerLooper(player: player, templateItem: item, timeRange: timeRange)
            player.play()
        }

        func stop() {
            player.pause()
            looper?.disableLooping()
            player.removeAllItems()
        }
    }
}

private struct Toolbar: ToolbarContent {
    @Environment(PrompterModel.self) private var model
    @AppStorage("textSize") private var fontSize = 34.0

    var body: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .navigation) {
            if model.projectFolder != nil {
                Button { model.closeProject() } label: { Label("Alle Projekte", systemImage: "chevron.left") }
                    .disabled(model.mode != .idle || model.saving)
                    .help("Projekt schließen und alle Projekte zeigen. Gespeichert ist schon alles.")
            }
        }
        ToolbarItem {
            if model.speakers.count > 1 {
                Picker("Person", selection: $model.person) {
                    Text("Alle Personen").tag(String?.none)
                    ForEach(model.speakers, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .disabled(model.mode != .idle)
                .help("Nur die Zeilen dieser Person anzeigen und aufnehmen")
            }
        }
        ToolbarItem {
            Menu {
                Picker("Kamera", selection: $model.cameraID) {
                    Text("Standardkamera").tag(String?.none)
                    ForEach(Recorder.cameras, id: \.uniqueID) { Text($0.localizedName).tag(Optional($0.uniqueID)) }
                }
                .pickerStyle(.inline)
                Picker("Hintergrund", selection: $model.background) {
                    ForEach(Background.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Kameraeffekte von macOS …") { model.showSystemCameraEffects() }
            } label: {
                Label("Kamera", systemImage: "video")
            }
            .labelStyle(.titleAndIcon)
            .disabled(model.isRecordingSession)
            .help("Kamera und Hintergrund")
        }
        ToolbarItem {
            Menu {
                Picker("Mikrofon", selection: $model.microphoneID) {
                    Text("Standardmikrofon").tag(String?.none)
                    ForEach(Recorder.microphones, id: \.uniqueID) { Text($0.localizedName).tag(Optional($0.uniqueID)) }
                }
                .pickerStyle(.inline)
                .disabled(model.isRecordingSession)
                Picker("Ich spreche als", selection: $model.voiceRange) {
                    ForEach(VoiceRange.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Mikrofon", systemImage: "mic")
            }
            .labelStyle(.titleAndIcon)
            .help("Mikrofon, und ob die Tonhöhe für eine Männer- oder Frauenstimme bewertet wird")
        }
        ToolbarItem {
            ControlGroup {
                Button { fontSize = max(16, fontSize - (fontSize > 24 ? 4 : 2)) } label: { Label("Text kleiner", systemImage: "textformat.size.smaller") }
                Button { fontSize = min(140, fontSize + (fontSize >= 24 ? 4 : 2)) } label: { Label("Text größer", systemImage: "textformat.size.larger") }
            }
            .help("Textgröße (⌘- und ⌘+)")
        }
    }
}

/// Zeigt das Bild des Segment-Players ohne Bedienelemente, auf Schwarz.
private struct SegmentView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// Zeigt die Ebene, in die der Recorder die verarbeiteten Kamerabilder legt, spiegelverkehrt wie bei FaceTime.
/// Die Aufnahme selbst ist nicht gespiegelt.
struct CameraPreview: NSViewRepresentable {
    let layer: CALayer

    func makeNSView(context: Context) -> PreviewView { PreviewView(content: layer) }

    func updateNSView(_ nsView: PreviewView, context: Context) {}

    /// Die Kamera-Ebene hängt als Unterebene darin: Die eigene Ebene einer View setzt AppKit beim Einsetzen
    /// zurück, auch ihre Spiegelung.
    final class PreviewView: NSView {
        private let content: CALayer

        init(content: CALayer) {
            self.content = content
            super.init(frame: .zero)
            layer = CALayer()
            wantsLayer = true
            layer?.addSublayer(content)
        }

        required init?(coder: NSCoder) { nil }

        /// Klicks gehen an den Knopf darüber.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.bounds = bounds
            content.position = CGPoint(x: bounds.midX, y: bounds.midY)
            content.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
            CATransaction.commit()
        }
    }
}

/// Nummer eines Worts in der aktuellen Zeile.
private struct WordIndex: TextAttribute {
    let value: Int
}

/// Zeichnet die aktuelle Zeile: Noch nicht gesagte Wörter gedimmt, gesagte voll. Das Weiß wischt mit weicher
/// Kante von links nach rechts über jedes Wort. `filled` zählt die vollen Wörter; der Nachkommaanteil ist der
/// Fortschritt im nächsten. Animiert man `filled`, läuft der Wisch über alle Wörter dazwischen.
struct SpokenWipe: TextRenderer, Animatable {
    var filled: Double
    var dim: Double

    var animatableData: Double {
        get { filled }
        set { filled = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                // Leerzeichen tragen keine Nummer; sie sind unsichtbar, gedimmt reicht.
                let share = run[WordIndex.self].map { min(1, max(0, filled - Double($0.value))) } ?? 0
                if share >= 1 {
                    context.draw(run)
                    continue
                }
                var base = context
                base.opacity = dim
                base.draw(run)
                guard share > 0 else { continue }
                let rect = run.typographicBounds.rect
                let edge = rect.height * 0.8
                let x = rect.minX - edge + (rect.width + edge) * share
                context.drawLayer { layer in
                    layer.draw(run)
                    // Nur so weit wie der Fortschritt deckend, danach weich auslaufend.
                    layer.blendMode = .destinationIn
                    layer.fill(Path(rect.insetBy(dx: -edge, dy: -rect.height)),
                               with: .linearGradient(Gradient(colors: [.white, .clear]),
                                                     startPoint: CGPoint(x: x, y: rect.midY),
                                                     endPoint: CGPoint(x: x + edge, y: rect.midY)))
                }
            }
        }
    }
}

private struct IsTopLine: LayoutValueKey {
    static let defaultValue = false
}

/// Stapelt die Zeilen untereinander und legt die oberste sichtbare an die Oberkante; Zeilen davor liegen darüber,
/// außerhalb des Bereichs. Wechselt sie, gleitet der ganze Stapel dorthin.
private struct LineStack: Layout {
    var spacing: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        let first = subviews.firstIndex { $0[IsTopLine.self] } ?? 0
        let visible = sizes[first...].map(\.height).reduce(0) { $0 + $1 + spacing } - spacing
        return CGSize(width: proposal.width ?? sizes.map(\.width).max() ?? 0, height: proposal.height ?? max(0, visible))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)) }
        let first = subviews.firstIndex { $0[IsTopLine.self] } ?? 0
        var y = bounds.minY - sizes[..<first].map(\.height).reduce(0) { $0 + $1 + spacing }
        for (subview, size) in zip(subviews, sizes) {
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: size.height))
            y += size.height + spacing
        }
    }
}
