import AppKit

/// SwiftUI owns the window delegate. Forward its callbacks while checking document changes on close.
@MainActor
final class EditorCloseGuard: NSObject, NSWindowDelegate {
    private weak var original: NSWindowDelegate?
    private weak var host: EditorHost?
    private var checking = false

    func install(on window: NSWindow, host: EditorHost) {
        guard window.delegate !== self else { return }
        self.host = host
        original = window.delegate
        window.delegate = self
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !checking, let host else { return false }
        checking = true
        Task {
            defer { checking = false }
            guard await host.confirmLeaving(closing: true), original?.windowShouldClose?(sender) != false else { return }
            host.printer.finish("Window closed")
            sender.close()
        }
        return false
    }
}

@MainActor
final class AppLifecycle: NSObject, NSApplicationDelegate {
    let host = EditorHost()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard host.view?.window?.isVisible == true else { return .terminateNow }
        Task { sender.reply(toApplicationShouldTerminate: await host.confirmLeaving(closing: true)) }
        return .terminateLater
    }
}
