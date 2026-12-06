import SwiftUI

@main
struct NiimBlueApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
    private var host: EditorHost { lifecycle.host }

    var body: some Scene {
        Window("NiimBlue", id: "editor") {
            EditorWindow(host: host, printer: host.printer)
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 1120, height: 780)
        .commands { EditorCommands(host: host) }
    }
}

private struct EditorCommands: Commands {
    @ObservedObject var host: EditorHost

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Label") { Task { await host.perform(.new) } }
                .keyboardShortcut("n").disabled(host.busy || !host.documentCommandsEnabled)
            Button("Open Label…") { Task { await host.perform(.open) } }
                .keyboardShortcut("o").disabled(host.busy || !host.documentCommandsEnabled)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { Task { await host.history("undo") } }.keyboardShortcut("z")
            Button("Redo") { Task { await host.history("redo") } }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { Task { await host.perform(.save) } }
                .keyboardShortcut("s").disabled(host.busy || !host.documentCommandsEnabled)
            Button("Save As…") { Task { await host.perform(.saveAs) } }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(host.busy || !host.documentCommandsEnabled)
        }
    }
}

private struct EditorWindow: View {
    @ObservedObject var host: EditorHost
    @ObservedObject var printer: PrinterTransport
    @State private var requestedFile: URL?

    private var fileToOpen: URL? {
        host.documentCommandsEnabled && !host.busy ? requestedFile : nil
    }

    var body: some View {
        EditorView(host: host)
            .onOpenURL { url in
                if url.isFileURL && url.pathExtension.lowercased() == "niimblue" { requestedFile = url }
            }
            .onChange(of: fileToOpen) { _, url in
                guard let url else { return }
                requestedFile = nil
                Task { await host.perform(.open, opening: url) }
            }
            .toolbar {
                ToolbarItemGroup {
                    Button("New Label", systemImage: "doc.badge.plus") { Task { await host.perform(.new) } }
                        .help("New Label")
                        .disabled(host.busy || !host.documentCommandsEnabled)
                    Button("Open Label…", systemImage: "folder") { Task { await host.perform(.open) } }
                        .help("Open Label…")
                        .disabled(host.busy || !host.documentCommandsEnabled)
                    Button("Save", systemImage: "square.and.arrow.down") { Task { await host.perform(.save) } }
                        .help("Save")
                        .disabled(host.busy || !host.documentCommandsEnabled)
                }
            }
            .sheet(isPresented: $printer.picking) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Choose a NIIMBOT printer").font(.headline)
                    if printer.devices.isEmpty { ProgressView("Searching for printers…") }
                    ForEach(printer.devices) { device in
                        Button(device.name) { printer.choose(device) }
                    }
                    Divider()
                    Button("Cancel") { printer.finish("Selection cancelled") }.keyboardShortcut(.cancelAction)
                }
                .padding(24).frame(minWidth: 300).interactiveDismissDisabled()
            }
    }
}
