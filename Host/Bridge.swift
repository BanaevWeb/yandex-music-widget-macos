import AppKit
import WebKit

struct BrowserTrack: Decodable {
    let title: String
    let artist: String
    let artwork: String
    let playing: Bool
    let elapsed: Double
    let duration: Double
}

enum BrowserResult {
    case response(String)
    case unavailable(String)
}

final class MusicWebPlayer: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    private static let home = URL(string: "https://music.yandex.ru/")!
    private static let passport: URL = {
        var url = URLComponents(string: "https://passport.yandex.ru/auth")!
        url.queryItems = [URLQueryItem(name: "retpath", value: home.absoluteString)]
        return url.url!
    }()

    private static let playerFrame = NSRect(x: 0, y: 0, width: 1100, height: 760)

    private let webView: WKWebView
    private var backgroundPanel: NSPanel?
    private let script: String?
    private var loginWindow: NSWindow?
    private var loginView: WKWebView?
    private var loginRedirect: URL?
    private var resumeAfterLogin = false
    private var playDeadline: Date?
    private var evaluatingCommand = false
    private var commandRefresh: Task<Void, Never>?
    private var latestCommand = UUID()
    private var ready = false
    private var failure: String?
    var onChange: (() -> Void)?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.inactiveSchedulingPolicy = .none
        webView = WKWebView(frame: Self.playerFrame, configuration: config)
        script = Bundle.main.url(forResource: "player", withExtension: "js")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    func start() { loadMusic(URLRequest(url: Self.home, timeoutInterval: 30)) }

    private func loadMusic(_ request: URLRequest) {
        if backgroundPanel == nil { prepareBackgroundPanel() }
        failure = nil
        ready = false
        loginRedirect = nil
        webView.load(request)
    }

    func command(_ command: WidgetCommand) {
        commandRefresh?.cancel()
        latestCommand = UUID()
        if command == .playPause {
            if loginWindow != nil {
                focusLoginWindow()
                return
            }
            if let loginRedirect {
                beginLogin(at: loginRedirect)
                return
            }
            playDeadline = Date().addingTimeInterval(30)
            if failure != nil { start() }
            runPendingPlay()
        } else if ready && webView.url.map(Self.isMusic) == true {
            playDeadline = nil
            let id = latestCommand
            evaluate(command.rawValue) { [weak self] _ in
                guard let self, self.latestCommand == id else { return }
                self.refreshAfterCommand()
            }
        }
    }

    func readState(_ completion: @escaping (BrowserResult) -> Void) {
        if let failure {
            completion(.unavailable(failure))
        } else if loginWindow != nil || loginRedirect != nil {
            completion(.response("NEEDSLOGIN"))
        } else if !ready {
            completion(.unavailable("Загрузка Яндекс Музыки…"))
        } else {
            runPendingPlay()
            evaluate("state", completion: completion)
        }
    }

    private func runPendingPlay() {
        guard ready, loginWindow == nil, !evaluatingCommand, webView.url.map(Self.isMusic) == true,
              let deadline = playDeadline else { return }
        guard deadline > Date() else {
            playDeadline = nil
            resumeAfterLogin = false
            return
        }
        let finishingLogin = resumeAfterLogin
        let id = latestCommand
        evaluatingCommand = true
        evaluate(finishingLogin ? "start" : "playPause") { [weak self] result in
            guard let self else { return }
            self.evaluatingCommand = false
            guard self.latestCommand == id else {
                self.runPendingPlay()
                return
            }
            switch result {
            case .response("NEEDSLOGIN") where !finishingLogin:
                self.beginLogin()
            case .response("OK"):
                self.playDeadline = nil
                self.resumeAfterLogin = false
                self.refreshAfterCommand(ensuring: finishingLogin ? "ensurePlay" : nil)
            case .response("STARTING"), .response("PAUSING"):
                self.playDeadline = nil
                let target = if case .response("STARTING") = result { "ensurePlay" } else { "ensurePause" }
                self.refreshAfterCommand(ensuring: target)
            default:
                break
            }
        }
    }

    private func evaluate(_ action: String, completion: @escaping (BrowserResult) -> Void) {
        guard let script, webView.url.map(Self.isMusic) == true else {
            completion(.unavailable("Плеер ещё не готов"))
            return
        }
        webView.evaluateJavaScript(script + "(\"" + action + "\")") { output, error in
            if let value = output as? String {
                completion(.response(value))
            } else {
                if let error { Log.write("Web player JS: \((error as NSError).code)") }
                completion(.unavailable("Плеер ещё не готов"))
            }
        }
    }

    private func refreshAfterCommand(ensuring target: String? = nil) {
        onChange?()
        commandRefresh?.cancel()
        commandRefresh = Task { @MainActor [weak self] in
            var pendingTarget = target
            // Player state can lag a click while a new track buffers.
            for delay in [65, 110, 150, 300, 450] {
                do { try await Task.sleep(for: .milliseconds(delay)) }
                catch { return }
                guard let self else { return }
                if delay >= 150, let action = pendingTarget {
                    let result: BrowserResult = await withCheckedContinuation { continuation in
                        self.evaluate(action) { continuation.resume(returning: $0) }
                    }
                    guard !Task.isCancelled else { return }
                    if case .response("AT_TARGET") = result { pendingTarget = nil }
                }
                self.onChange?()
            }
        }
    }

    private func beginLogin(at url: URL = MusicWebPlayer.passport) {
        playDeadline = nil
        resumeAfterLogin = true
        failure = nil
        let config = WKWebViewConfiguration()
        config.websiteDataStore = webView.configuration.websiteDataStore
        let bounds = NSRect(x: 0, y: 0, width: 600, height: 690)
        let view = WKWebView(frame: bounds, configuration: config)
        view.navigationDelegate = self
        view.uiDelegate = self

        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Вход в Яндекс ID"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = view
        window.center()
        loginView = view
        loginWindow = window
        focusLoginWindow()
        // Attach the view to the visible window before starting the sign-in flow.
        view.load(URLRequest(url: url, timeoutInterval: 30))
        onChange?()
    }

    private func focusLoginWindow() {
        NSApp.activate()
        loginWindow?.makeKeyAndOrderFront(nil)
    }

    private func hideLogin() {
        loginView?.navigationDelegate = nil
        loginView?.uiDelegate = nil
        loginView?.stopLoading()
        loginWindow?.orderOut(nil)
        loginWindow = nil
        loginView = nil
    }

    private func finishLogin(_ request: URLRequest) {
        guard loginWindow != nil else { return }
        loadMusic(request)
        hideLogin()
        onChange?()
    }

    private func prepareBackgroundPanel() {
        let origin = NSScreen.main?.visibleFrame.origin ?? .zero
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: NSSize(width: 1, height: 1)),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.alphaValue = 0
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        backgroundPanel = panel
        attachInBackground()
        // WebKit suppresses animation frames for a detached view. The music page
        // needs them during startup, so keep its view attached to this transparent panel.
        panel.orderBack(nil)
    }

    private func attachInBackground() {
        webView.removeFromSuperview()
        webView.autoresizingMask = []
        webView.frame = Self.playerFrame
        backgroundPanel?.contentView?.addSubview(webView)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        resumeAfterLogin = false
        playDeadline = nil
        hideLogin()
        onChange?()
        return false
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
            return
        }
        guard let url = action.request.url else {
            decisionHandler(.cancel)
            return
        }

        if view === loginView {
            if Self.isMusic(url) {
                decisionHandler(.cancel)
                finishLogin(action.request)
            } else {
                decisionHandler(Self.isLogin(url) ? .allow : .cancel)
            }
        } else if Self.isLogin(url) {
            decisionHandler(.cancel)
            loginRedirect = url
            if playDeadline != nil { beginLogin(at: url) }
            else { onChange?() }
        } else {
            decisionHandler(Self.isMusic(url) ? .allow : .cancel)
        }
    }

    func webView(_ view: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if view === loginView, let url = action.request.url, Self.isLogin(url) {
            view.load(action.request)
        }
        return nil
    }

    func webView(_ view: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if view === webView { ready = false }
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard view === webView else { return }
        failure = nil
        ready = true
        if resumeAfterLogin { playDeadline = Date().addingTimeInterval(30) }
        onChange?()
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadFailed(view, error)
    }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadFailed(view, error)
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        if view === loginView {
            loadFailed(view, NSError(domain: WKError.errorDomain, code: WKError.webContentProcessTerminated.rawValue))
        } else if view === webView {
            start()
            onChange?()
        }
    }

    private func loadFailed(_ view: WKWebView, _ error: Error) {
        let error = error as NSError
        guard error.domain != NSURLErrorDomain || error.code != NSURLErrorCancelled else { return }
        Log.write("Web player navigation: \(error.domain) \(error.code)")
        if view === loginView {
            hideLogin()
            failure = "Вход не загрузился. Нажмите ▶ для повтора"
        } else if view === webView {
            ready = false
            failure = "Не удалось загрузить. Нажмите ▶ для повтора"
        } else {
            return
        }
        resumeAfterLogin = false
        playDeadline = nil
        onChange?()
    }

    private static func isMusic(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == home.host
    }

    private static func isLogin(_ url: URL) -> Bool {
        guard url.scheme == "https" else { return false }
        switch url.host {
        case "passport.yandex.ru", "id.yandex.ru", "smartcaptcha.yandexcloud.net":
            return true
        case "yandex.ru":
            return url.path == "/showcaptcha" || url.path == "/user-id"
        default:
            return false
        }
    }
}
