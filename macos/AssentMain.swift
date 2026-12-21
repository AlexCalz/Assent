import AppKit
import WebKit

/// Native shell for the Assent control plane.
///
/// Starts the bundled Python server on 127.0.0.1 and shows it in a window.
/// Quit stops the server. A second launch brings the existing window forward.
let appDelegate = AppDelegate()

@main
enum AssentEntry {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = appDelegate
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate {
    private var window: NSWindow!
    private var webView: WKWebView!
    private var statusLabel: NSTextField!
    private var server: Process?
    private var logHandle: FileHandle?
    private var errorLogHandle: FileHandle?
    private let logLock = NSLock()
    private var port: UInt16 = 0
    private var didShowFailure = false

    private let logURL: URL = {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Assent", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("server.log")
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if handOffToRunningInstance() {
            return
        }
        installMenu()
        buildWindow()
        do {
            try startServer()
        } catch {
            fail("Assent could not start.", detail: error.localizedDescription)
            return
        }
        let port = self.port
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ready = self?.waitUntilReady(port: port) ?? false
            DispatchQueue.main.async {
                guard let self else { return }
                if ready {
                    let url = URL(string: "http://127.0.0.1:\(port)/")!
                    self.webView.load(URLRequest(url: url))
                } else {
                    self.fail(
                        "Assent could not open the control plane.",
                        detail: self.logTail()
                    )
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopServer()
    }

    // MARK: - Single instance

    private func handOffToRunningInstance() -> Bool {
        let identifier = Bundle.main.bundleIdentifier ?? "com.alexcalzada.assent"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .filter { $0.processIdentifier != getpid() }
        guard let other = others.first else { return false }
        other.activate(options: [.activateAllWindows])
        NSApp.terminate(nil)
        return true
    }

    // MARK: - Window

    private func buildWindow() {
        let configuration = WKWebViewConfiguration()
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 820), configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.autoresizingMask = [.width, .height]

        let container = NSView(frame: webView.frame)
        webView.frame = container.bounds
        container.addSubview(webView)

        let label = NSTextField(labelWithString: "Starting Assent…")
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = NSColor(srgbRed: 0.32, green: 0.33, blue: 0.35, alpha: 1)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        statusLabel = label

        window = NSWindow(
            contentRect: container.frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Assent"
        window.minSize = NSSize(width: 1040, height: 680)
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .white
        window.titlebarAppearsTransparent = false
        window.tabbingMode = .disallowed
        window.contentView = container
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("AssentMainWindow")
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func installMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "About Assent", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Assent", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(
            title: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Assent", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        editItem.submenu = edit
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.zoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }

    // MARK: - Server

    private func startServer() throws {
        guard let resources = Bundle.main.resourceURL else {
            throw CocoaError(.fileNoSuchFile)
        }
        let pythonURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/AssentServer")
        let pythonHome = resources.appendingPathComponent("python")
        let runtime = resources.appendingPathComponent("runtime")
        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
            throw NSError(
                domain: "Assent",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The copy of Assent is missing its runtime. Download it again."]
            )
        }

        let port = try freeLoopbackPort()
        self.port = port

        FileManager.default.createFile(atPath: logURL.path, contents: Data())
        // Hand the log file to the process directly. A pipe drained from a
        // readability handler can stall the server before it starts listening.
        logHandle = try FileHandle(forWritingTo: logURL)
        errorLogHandle = try FileHandle(forWritingTo: logURL)

        let process = Process()
        process.executableURL = pythonURL
        process.arguments = ["-m", "assent.app", "--host", "127.0.0.1", "--port", String(port)]
        process.currentDirectoryURL = runtime
        var env = ProcessInfo.processInfo.environment
        for key in ["PYTHONHOME", "PYTHONPATH", "VIRTUAL_ENV", "PYTHONSTARTUP"] {
            env.removeValue(forKey: key)
        }
        env["PYTHONHOME"] = pythonHome.path
        env["PYTHONPATH"] = runtime.path
        env["PYTHONNOUSERSITE"] = "1"
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["ASSENT_PARENT_PID"] = String(getpid())
        process.environment = env
        process.standardOutput = logHandle
        process.standardError = errorLogHandle
        server = process
        try process.run()
    }

    private func stopServer() {
        guard let server, server.isRunning else { return }
        server.terminate()
    }

    private func waitUntilReady(port: UInt16) -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if portIsOpen(port) {
                return true
            }
            if let server, !server.isRunning {
                return false
            }
            usleep(50_000)
        }
        return portIsOpen(port)
    }

    private func logTail() -> String {
        logLock.lock()
        defer { logLock.unlock() }
        guard
            let data = try? Data(contentsOf: logURL),
            let text = String(data: data, encoding: .utf8),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return "Nothing was written to \(logURL.path)."
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(14).joined(separator: "\n")
    }

    private func fail(_ message: String, detail: String) {
        guard !didShowFailure else { return }
        didShowFailure = true
        statusLabel?.stringValue = message
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        NSApp.terminate(nil)
    }

    // MARK: - Web view

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        statusLabel?.isHidden = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail("Assent could not open the control plane.", detail: error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        fail("Assent lost the control plane.", detail: error.localizedDescription)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if url.scheme == "http" || url.scheme == "https" {
            let host = url.host ?? ""
            if host == "127.0.0.1" || host == "localhost" {
                decisionHandler(.allow)
            } else {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            }
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url, url.host != "127.0.0.1" && url.host != "localhost" {
            NSWorkspace.shared.open(url)
        } else if let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

private func freeLoopbackPort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    if fd < 0 {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { close(fd) }

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bindResult = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if bindResult != 0 {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    var bound = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &bound) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            getsockname(fd, $0, &length)
        }
    }
    if nameResult != 0 {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    return CFSwapInt16BigToHost(bound.sin_port)
}

private func portIsOpen(_ port: UInt16) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    if fd < 0 {
        return false
    }
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = CFSwapInt16HostToBig(port)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    return result == 0
}
