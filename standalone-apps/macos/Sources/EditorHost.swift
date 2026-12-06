import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension UTType {
    static let niimBlueLabel = UTType(exportedAs: "app.niimblue.label", conformingTo: .json)
}

/// Serve the embedded Vite build from a stable origin, including root-relative assets.
final class EditorAssets: NSObject, WKURLSchemeHandler {
    let fonts = SystemFonts()
    static let home = URL(string: "niimblue://editor/index.html")!
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        do {
            guard let url = task.request.url, url.host == "editor", let path = url.path.removingPercentEncoding,
                  let root = Bundle.main.resourceURL?.appendingPathComponent("web") else { throw URLError(.badURL) }
            let file: URL
            if path.hasPrefix("/installed-fonts/") {
                guard let font = fonts.file(for: path) else { throw URLError(.fileDoesNotExist) }
                file = font
            } else {
                file = root.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
                guard file.path.hasPrefix(root.path + "/") else { throw URLError(.badURL) }
            }
            let data = try Data(contentsOf: file)
            let mime = file.pathExtension == "js" ? "text/javascript" :
                UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
            task.didReceive(data)
            task.didFinish()
        } catch { task.didFailWithError(error) }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

final class EditorHost: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    let printer = PrinterTransport()
    private let assets = EditorAssets()
    weak var view: WKWebView?
    private var documentURL: URL? {
        didSet {
            view?.window?.representedURL = documentURL
            view?.window?.title = documentURL?.deletingPathExtension().lastPathComponent ?? "NiimBlue"
        }
    }
    let closeGuard = EditorCloseGuard()
    @Published private(set) var busy = false
    @Published private(set) var documentCommandsEnabled = false

    func makeView() -> WKWebView {
        let config = WKWebViewConfiguration()
        if CommandLine.arguments.contains("--verify-editor") || CommandLine.arguments.contains("--verify-document-files") {
            config.websiteDataStore = .nonPersistent()
        }
        config.setURLSchemeHandler(assets, forURLScheme: "niimblue")
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "niimPrinter")
        let view = WKWebView(frame: .zero, configuration: config)
        documentURL = nil
        self.view = view
        printer.webView = view
        view.navigationDelegate = self
        view.uiDelegate = self
        view.load(URLRequest(url: EditorAssets.home))
        return view
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        if action.targetFrame?.isMainFrame == true && url?.scheme == "niimblue" && url?.host == "editor"
            && url?.path == "/index.html" { decisionHandler(.allow); return }
        decisionHandler(.cancel)
        if action.navigationType == .linkActivated, let url, ["https", "http"].contains(url.scheme) {
            NSWorkspace.shared.open(url)
        }
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.host == "editor",
              message.frameInfo.request.url?.scheme == "niimblue",
              let body = message.body as? [String: Any] else { replyHandler(nil, "Invalid request"); return }
        switch body["action"] as? String {
        case "importSvgIcons":
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.svg]
            panel.allowsMultipleSelection = true
            guard panel.runModal() == .OK else { replyHandler([], nil); return }
            do {
                let icons = try panel.urls.map { try String(contentsOf: $0, encoding: .utf8) }
                replyHandler(icons, nil)
            } catch { replyHandler(nil, error.localizedDescription) }
        case "documentCommands": documentCommandsEnabled = body["enabled"] as? Bool == true; replyHandler("ok", nil)
        case "fontFaces":
            guard let family = body["family"] as? String else { replyHandler(nil, "Invalid font family"); return }
            replyHandler(assets.fonts.faces(for: family), nil)
        case "fontFamilies":
            let families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }
            replyHandler(families, nil)
        case "ping": replyHandler("ok", nil)
        case "connect": printer.connect(prefixes: body["prefixes"] as? [String] ?? [], reply: replyHandler)
        case "write":
            guard let bytes = body["bytes"] as? [UInt8] else { replyHandler(nil, "Invalid bytes"); return }
            printer.write(Data(bytes), reply: replyHandler)
        case "disconnect": printer.finish("Disconnected"); replyHandler("ok", nil)
        case "confirmSwitch":
            Task { @MainActor in
                let allowed = await confirmLeaving(closing: false)
                replyHandler(allowed ? "ok" : "cancel", nil)
            }
        case "systemPrint":
            guard let pages = body["pages"] as? [String], !pages.isEmpty,
                  let dpmm = body["dpmm"] as? Double, dpmm.isFinite, dpmm > 0 else {
                replyHandler(nil, "Invalid print job"); return
            }
            let pdf = PDFDocument()
            for encoded in pages {
                guard let data = Data(base64Encoded: encoded), let bitmap = NSBitmapImageRep(data: data) else {
                    replyHandler(nil, "Invalid print image"); return
                }
                let pointsPerDot = 72 / (25.4 * dpmm)
                let size = NSSize(width: Double(bitmap.pixelsWide) * pointsPerDot, height: Double(bitmap.pixelsHigh) * pointsPerDot)
                let image = NSImage(size: size)
                image.addRepresentation(bitmap)
                guard let page = PDFPage(image: image) else { replyHandler(nil, "Invalid PDF page"); return }
                pdf.insert(page, at: pdf.pageCount)
            }
            guard let op = pdf.printOperation(for: NSPrintInfo.shared, scalingMode: .pageScaleNone, autoRotate: true) else {
                replyHandler(nil, "Print panel unavailable"); return
            }
            replyHandler(op.run() ? "ok" : "cancel", nil)
        case "export":
            guard let name = body["filename"] as? String, let mime = body["mime"] as? String,
                  let encoded = body["base64Data"] as? String, let data = Data(base64Encoded: encoded),
                  let type = ["image/png": UTType.png, "application/json": UTType.json][mime] else {
                replyHandler(nil, "Invalid export"); return
            }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = (name as NSString).lastPathComponent
            panel.allowedContentTypes = [type == .json && (name as NSString).pathExtension.lowercased() == "niimblue" ? .niimBlueLabel : type]
            guard panel.runModal() == .OK, let url = panel.url else { replyHandler("cancel", nil); return }
            do { try data.write(to: url, options: .atomic); replyHandler("ok", nil) }
            catch { replyHandler(nil, error.localizedDescription) }
        case "detachDocument": documentURL = nil; replyHandler("ok", nil)
        default: replyHandler(nil, "Unknown request")
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let window = webView.window { closeGuard.install(on: window, host: self) }
        let verifyEditor = CommandLine.arguments.contains("--verify-editor")
        guard verifyEditor || CommandLine.arguments.contains("--verify-document-files") else { return }
        Task { @MainActor in
            do {
                if verifyEditor { try await verifyDocuments(in: webView) }
                else { try await verifyDocumentFiles(in: webView) }
                print("Editor and bridge ready")
                fflush(stdout)
                exit(EXIT_SUCCESS)
            } catch {
                print("Editor check failed: \(error.localizedDescription) \(error as NSError)")
            }
            fflush(stdout)
            exit(EXIT_FAILURE)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        documentCommandsEnabled = false
        printer.finish("Editor closed")
        documentURL = nil
        webView.reload()
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        completionHandler(panel.runModal() == .OK ? panel.urls : nil)
    }

    @MainActor func history(_ command: String) async {
        guard !busy, let view, view.window?.isKeyWindow == true else { return }
        do {
            _ = try await view.callAsyncJavaScript("await window.niimDocument?.history(command); return true",
                                                  arguments: ["command": command], in: nil, contentWorld: .page)
        } catch { NSAlert(error: error).runModal() }
    }

    enum DocumentCommand { case new, open, save, saveAs }

    @MainActor func perform(_ action: DocumentCommand, opening file: URL? = nil) async {
        guard documentCommandsEnabled, !busy, let view else { return }
        busy = true
        defer { busy = false }
        do {
            switch action {
            case .save, .saveAs:
                _ = try await save(view, asCopy: action == .saveAs)
                return
            case .new:
                guard try await mayLeave(view, closing: false) else { return }
                _ = try await view.callAsyncJavaScript("await window.niimDocument.newLabel(); return true", in: nil, contentWorld: .page)
                return
            case .open: break
            }
            let url: URL
            if let file {
                url = file
            } else {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.niimBlueLabel, .json]
                guard panel.runModal() == .OK, let selected = panel.url else { return }
                url = selected
            }
            guard try await mayLeave(view, closing: false) else { return }
            try await openDocument(view, at: url)
        } catch { NSAlert(error: error).runModal() }
    }

    @MainActor func openDocument(_ view: WKWebView, at url: URL) async throws {
        let json = try String(contentsOf: url, encoding: .utf8)
        _ = try await view.callAsyncJavaScript("await window.niimDocument.open(json); return true",
                                              arguments: ["json": json], in: nil, contentWorld: .page)
        documentURL = url
    }

    @MainActor func confirmLeaving(closing: Bool) async -> Bool {
        guard !busy else { return false }
        guard let view else { return true }
        busy = true
        defer { busy = false }
        do { return try await mayLeave(view, closing: closing) }
        catch { NSAlert(error: error).runModal(); return false }
    }

    @MainActor private func mayLeave(_ view: WKWebView, closing: Bool) async throws -> Bool {
        guard try await view.evaluateJavaScript("window.niimDocument?.dirty() ?? false") as? Bool == true else { return true }
        let alert = NSAlert()
        alert.messageText = closing ? String(localized: "Save changes before closing?") : String(localized: "Save changes to the current label?")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Discard Changes"))
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return try await save(view, asCopy: false)
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    @MainActor private func save(_ view: WKWebView, asCopy: Bool) async throws -> Bool {
        if !asCopy && documentURL == nil,
           try await view.evaluateJavaScript("window.niimDocument.saveLibrary()") as? Bool == true { return true }
        var destination = documentURL
        if asCopy || destination?.pathExtension.lowercased() != "niimblue" {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.niimBlueLabel]
            panel.directoryURL = documentURL?.deletingLastPathComponent()
            panel.nameFieldStringValue = (documentURL?.deletingPathExtension().lastPathComponent ?? "Label") + ".niimblue"
            guard panel.runModal() == .OK else { return false }
            destination = panel.url
        }
        guard let destination else { return false }
        try await writeDocument(view, to: destination)
        return true
    }

    @MainActor func writeDocument(_ view: WKWebView, to destination: URL) async throws {
        let result = try await view.evaluateJavaScript("""
            ({json: JSON.stringify(window.niimDocument.read()), snapshot: window.niimDocument.snapshot()})
            """)
        guard let payload = result as? [String: String], let json = payload["json"], let snapshot = payload["snapshot"]
            else { throw CocoaError(.fileWriteUnknown) }
        try Data(json.utf8).write(to: destination, options: .atomic)
        documentURL = destination
        _ = try await view.callAsyncJavaScript("window.niimDocument.saved(snapshot); return true",
                                              arguments: ["snapshot": snapshot], in: nil, contentWorld: .page)
    }
}

struct EditorView: NSViewRepresentable {
    let host: EditorHost
    func makeNSView(context: Context) -> WKWebView { host.makeView() }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
