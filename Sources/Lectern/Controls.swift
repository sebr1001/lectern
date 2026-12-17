import SwiftUI

/// Die Knopfreihe unter der Zeitleiste, wie bei einem Rekorder: in der Mitte rund Abbrechen, Aufnehmen/Pause/
/// Fortsetzen in einem Knopf und Fertig. Abbrechen verwirft, Fertig speichert. Ist der gewählte Satz schon
/// aufgenommen, steht in der Mitte Neu aufnehmen, daneben dasselbe für seinen Abschnitt und für alles ab hier.
struct ControlRow: View {
    @Environment(PrompterModel.self) private var model
    @State private var confirmCancel = false

    var body: some View {
        recorder
            .confirmationDialog("Aufnahme verwerfen?", isPresented: $confirmCancel) {
                Button("Verwerfen", role: .destructive) { Task { await model.cancel() } }
                Button("Nicht verwerfen", role: .cancel) {}
            } message: {
                Text(model.cancelWarning ?? "")
            }
    }

    private var recorder: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                if model.isRunning { retakeButton }
                info
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            GlassEffectContainer(spacing: 20) {
                HStack(alignment: .top, spacing: 20) {
                if model.isRecordingSession {
                    cancelButton.buttonStyle(RoundButtonStyle())
                    toggleButton.buttonStyle(RoundButtonStyle(size: 48, prominent: model.mode != .recording))
                    finishButton.buttonStyle(RoundButtonStyle())
                } else if model.mode == .following {
                    endButton.buttonStyle(RoundButtonStyle(size: 48))
                } else if model.isDone(model.index) {
                    if let section = model.section {
                        redoButton(.section, "Abschnitt neu", "text.justify.left",
                                   help: "Alle \(section.count) Sätze dieses Abschnitts nacheinander neu aufnehmen. Danach wird das Video gespeichert.")
                            .buttonStyle(RoundButtonStyle())
                    }
                    redoButton(.sentence, "Neu aufnehmen", "record.circle",
                               help: "Diesen Satz neu aufnehmen. Er ersetzt den alten im Video, danach wird gespeichert (Leertaste)")
                        .keyboardShortcut(.space, modifiers: [])
                        .buttonStyle(RoundButtonStyle(size: 48, prominent: true))
                    if model.index < model.cues.count - 1 {
                        redoButton(.rest, "Ab hier neu", "forward.end",
                                   help: "Alle Sätze ab hier bis zum Ende nacheinander neu aufnehmen. Danach wird das Video gespeichert.")
                            .buttonStyle(RoundButtonStyle())
                    }
                } else {
                    toggleButton.buttonStyle(RoundButtonStyle(size: 48, prominent: true))
                }
                }
            }

            HStack(spacing: 12) {
                saving
                clock
                if model.mode == .idle { followButton }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    // MARK: Bausteine

    /// Ein Knopf für Aufnehmen, Pause und Fortsetzen (Leertaste).
    private var toggleButton: some View {
        Button {
            Task {
                switch model.mode {
                case .recording: await model.pause()
                case .paused: await model.resume()
                case .idle: await model.start(record: true)
                case .following: break
                }
            }
        } label: {
            switch model.mode {
            case .recording: Label("Pause", systemImage: "pause.fill")
            case .paused: Label("Fortsetzen", systemImage: "play.fill")
            default: Label("Aufnehmen", systemImage: "record.circle")
            }
        }
        .keyboardShortcut(.space, modifiers: [])
        .help(model.mode == .recording ? "Aufnahme anhalten, ohne zu speichern (Leertaste)"
              : model.mode == .paused ? "Ab dem angezeigten Satz weiter aufnehmen (Leertaste)"
              : "Ab diesem Satz die Sätze aufnehmen, die noch fehlen (Leertaste)")
    }

    private func redoButton(_ redo: PrompterModel.Redo, _ title: String, _ icon: String, help: String) -> some View {
        Button { Task { await model.start(record: true, redo: redo) } } label: { Label(title, systemImage: icon) }
            .help(help)
    }

    /// Hält an und fragt nach, bevor etwas gelöscht wird.
    private var cancelButton: some View {
        Button {
            Task {
                await model.pause()
                if model.cancelWarning == nil { await model.cancel() } else { confirmCancel = true }
            }
        } label: {
            Label("Abbrechen", systemImage: "xmark")
        }
        .keyboardShortcut(.cancelAction)
        .help("Was seit dem Start aufgenommen wurde verwerfen, mit Rückfrage (Esc)")
    }

    private var finishButton: some View {
        Button { Task { await model.stop() } } label: { Label("Fertig", systemImage: "checkmark") }
            .keyboardShortcut("s", modifiers: .command)
            .help("Aufnahme beenden und Video speichern (⌘S)")
    }

    private var endButton: some View {
        Button { Task { await model.stop() } } label: { Label("Beenden", systemImage: "stop.fill") }
            .keyboardShortcut(.cancelAction)
            .help("Mitlesen beenden (Esc)")
    }

    private var followButton: some View {
        Button("Ohne Aufnahme starten") { Task { await model.start(record: false) } }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .help("Mitlesen ohne Aufnahme, zum Beispiel für eine Präsentation (⇧⌘R)")
    }

    private var retakeButton: some View {
        Button { model.retake() } label: { Label("Nochmal", systemImage: "arrow.counterclockwise") }
            .help("Diesen Satz von vorn (Pfeil hoch)")
    }

    @ViewBuilder private var info: some View {
        if let status = model.status {
            Text(status)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)
        }
        if model.lastVideo != nil, model.mode == .idle {
            if model.playback == nil {
                Button("Video abspielen") { Task { await model.play() } }
                    .help("Alle aufgenommenen Sätze hier im Fenster abspielen, ab dem gewählten Satz")
            } else {
                Button("Wiedergabe beenden") { model.stopPlayback() }
                    .keyboardShortcut(.cancelAction)
                    .help("Wiedergabe beenden (Esc)")
            }
            Button("Im Finder zeigen") { model.revealLastVideo() }
        }
    }

    @ViewBuilder private var saving: some View {
        if model.saving {
            ProgressView().controlSize(.small)
            Text("Video wird gespeichert …").foregroundStyle(.secondary).fixedSize()
        }
    }

    /// Läuft: roter Punkt und Dauer. Pausiert: die Dauer bis zur Pause.
    @ViewBuilder private var clock: some View {
        if let start = model.recordingStart {
            HStack(spacing: 6) {
                Circle().fill(.red).frame(width: 9, height: 9)
                Text(start, style: .timer).monospacedDigit()
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Aufnahmedauer")
        } else if model.mode == .paused {
            HStack(spacing: 6) {
                Text("Pausiert").foregroundStyle(.secondary)
                Text(Duration.seconds(model.recorded).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
            }
            .fixedSize()
            .accessibilityElement(children: .combine)
        }
    }
}

/// Runder Knopf aus Liquid Glass mit Beschriftung darunter; der hervorgehobene ist rot getönt.
struct RoundButtonStyle: ButtonStyle {
    var size = 36.0
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        RoundButton(configuration: configuration, size: size, prominent: prominent)
    }
}

private struct RoundButton: View {
    let configuration: ButtonStyleConfiguration
    let size: Double
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(spacing: 4) {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: size * 0.38, weight: .semibold))
                // Auf Rot weiß, auf hellem Glas dunkel.
                .foregroundStyle(prominent ? Color.white : Palette.text)
                .frame(width: size, height: size)
                .glassEffect(prominent ? .regular.tint(.red).interactive() : .regular.interactive(), in: .circle)
                // Gleiche Höhe für kleine und große Knöpfe, damit die Beschriftungen auf einer Linie stehen.
                .frame(height: 48)
            configuration.label
                .labelStyle(.titleOnly)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .opacity(isEnabled ? 1 : 0.4)
        .contentShape(Rectangle())
    }
}
