import SwiftUI

@main
struct LecternApp: App {
    @State private var model = PrompterModel()
    @AppStorage("textSize") private var fontSize = 34.0

    var body: some Scene {
        Window("Lectern", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 720, minHeight: 480)
        }
        .defaultSize(width: 1200, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Skript öffnen …") { model.openPanel() }
                    .keyboardShortcut("o")
                    .disabled(model.mode != .idle)
            }
            CommandGroup(before: .toolbar) {
                Button("Text größer") { fontSize = min(140, fontSize + (fontSize >= 24 ? 4 : 2)) }
                    .keyboardShortcut("+")
                Button("Text kleiner") { fontSize = max(16, fontSize - (fontSize > 24 ? 4 : 2)) }
                    .keyboardShortcut("-")
                Divider()
            }
        }
    }
}
