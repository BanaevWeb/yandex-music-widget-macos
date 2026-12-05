import Foundation

struct NowPlaying: Codable, Equatable {
    var title = ""
    var artist = ""
    var artworkURL = ""
    var isPlaying = false
    var elapsed: Double = 0
    var duration: Double = 0
    var hasTab = false
    var statusNote = ""
    var capturedAt = Date(timeIntervalSince1970: 0)
    static let empty = NowPlaying()
}

enum WidgetCommand: String {
    case playPause, next, previous

    func changedPlayback(from previous: NowPlaying, to current: NowPlaying) -> Bool {
        if current.hasTab != previous.hasTab || current.statusNote != previous.statusNote { return true }
        switch self {
        case .playPause:
            return current.isPlaying != previous.isPlaying
        case .next, .previous:
            return current.title != previous.title || current.artist != previous.artist ||
                current.artworkURL != previous.artworkURL || current.elapsed + 1 < previous.elapsed
        }
    }
}

enum Loopback {
    static let port: UInt16 = 47936
    static let playURL = URL(string: "yandexmusicwidget://play")!
    static let header = "X-YM-Widget"
    static let artworkHeader = "X-YM-Artwork"
    static var artworkURL: URL { URL(string: "http://127.0.0.1:\(port)/artwork")! }
    static var stateURL: URL { URL(string: "http://127.0.0.1:\(port)/state")! }
    static func commandURL(_ command: WidgetCommand) -> URL {
        URL(string: "http://127.0.0.1:\(port)/cmd/\(command.rawValue)")!
    }
}
