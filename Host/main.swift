import AppKit
import WidgetKit

final class HostDelegate: NSObject, NSApplicationDelegate {
    private let player = MusicWebPlayer()
    private let server = HTTPServer()
    private let artwork = ArtworkStore()
    private var statusItem: NSStatusItem?
    private var timer: Timer?
    private let stateLock = NSLock()
    private var payload = Data("{}".utf8)
    private var published = NowPlaying.empty
    private var polling = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        server.provideState = { [weak self] in self?.snapshot() ?? Data("{}".utf8) }
        server.provideArtwork = { [weak self] url in self?.artwork.data(for: url) }
        artwork.onChange = { WidgetCenter.shared.reloadTimelines(ofKind: "YandexMusicWidget") }
        server.handleCommand = { [weak self] command in
            DispatchQueue.main.async { self?.run(command) }
        }
        player.onChange = { [weak self] in self?.refreshStatus() }
        server.start()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "Виджет Яндекс Музыки")
        let menu = NSMenu()
        let refresh = menu.addItem(withTitle: "Обновить статус", action: #selector(refresh), keyEquivalent: "r")
        refresh.target = self
        let play = menu.addItem(withTitle: "Воспроизвести / пауза", action: #selector(playPause), keyEquivalent: "")
        play.target = self
        let status = menu.addItem(withTitle: "Загрузка Яндекс Музыки…", action: nil, keyEquivalent: "")
        status.tag = 100
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        item.menu = menu
        statusItem = item
        player.start()
        refreshStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    private func snapshot() -> Data {
        stateLock.lock()
        defer { stateLock.unlock() }
        return payload
    }

    @objc private func refresh() { refreshStatus() }

    @objc private func playPause() { run(.playPause) }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: { $0 == Loopback.playURL }) else { return }
        DispatchQueue.main.async { [weak self] in self?.run(.playPause) }
    }

    private func run(_ command: WidgetCommand) {
        player.command(command)
        refreshStatus()
    }

    private func refreshStatus() {
        guard !polling else { return }
        polling = true
        player.readState { [weak self] result in
            guard let self else { return }
            self.polling = false
            var state = NowPlaying.empty
            state.capturedAt = Date()
            switch result {
            case .unavailable(let reason):
                state.statusNote = reason
            case .response("NEEDSLOGIN"):
                state.statusNote = "Войти в Яндекс Музыку"
            case .response("NOPLAYER"):
                state.statusNote = "Включить Мою волну"
            case .response(let output):
                if let track = try? JSONDecoder().decode(BrowserTrack.self, from: Data(output.utf8)) {
                    state.title = track.title
                    state.artist = track.artist
                    state.isPlaying = track.playing
                    state.elapsed = track.elapsed
                    state.duration = track.duration
                    if let imageURL = URL(string: track.artwork), imageURL.scheme == "https",
                       let host = imageURL.host,
                       ["yandex.net", "yandex.ru", "yandex.com", "yandex.com.tr", "yastatic.net", "yastatic-net.ru"]
                        .contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                        state.artworkURL = imageURL.absoluteString
                    }
                    state.hasTab = true
                } else {
                    state.statusNote = "Не удалось прочитать состояние плеера"
                }
            }
            let display = state.hasTab ? [state.title, state.artist].filter { !$0.isEmpty }.joined(separator: " · ") : state.statusNote
            self.statusItem?.menu?.item(withTag: 100)?.title = display
            self.publish(state)
        }
    }

    private func publish(_ next: NowPlaying) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(next) {
            stateLock.lock()
            payload = data
            stateLock.unlock()
        }
        artwork.observe(next.artworkURL)
        let old = published
        if next.title != old.title || next.artist != old.artist || next.artworkURL != old.artworkURL ||
            next.isPlaying != old.isPlaying || next.hasTab != old.hasTab ||
            next.statusNote != old.statusNote || next.duration != old.duration ||
            abs(next.elapsed - (old.elapsed + (old.isPlaying ? max(0, next.capturedAt.timeIntervalSince(old.capturedAt)) : 0))) > 12 {
            published = next
            WidgetCenter.shared.reloadTimelines(ofKind: "YandexMusicWidget")
        }
    }
}

let app = NSApplication.shared
let delegate = HostDelegate()
app.delegate = delegate
app.run()
