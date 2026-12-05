import AppIntents
import ImageIO
import SwiftUI
import WidgetKit

// MARK: - Talking to the host

/// The extension is sandboxed, so every read and every command goes over loopback to the host
/// app, which is the only process allowed to drive the browser.
enum HostClient {
    static func fetchState() async -> NowPlaying {
        if let snapshot = await fetchSnapshot() { return snapshot }
        var offline = NowPlaying.empty
        offline.statusNote = "Включить Мою волну"
        return offline
    }

    private static func fetchSnapshot(timeout: TimeInterval = 1.5) async -> NowPlaying? {
        var request = makeRequest(Loopback.stateURL, timeout: timeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return decode(data)
    }

    private static func decode(_ data: Data) -> NowPlaying? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(NowPlaying.self, from: data)
    }

    static func makeRequest(_ url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("1", forHTTPHeaderField: Loopback.header)
        return request
    }

    static func send(_ command: WidgetCommand) async {
        var request = makeRequest(Loopback.commandURL(command), timeout: 1.5)
        request.httpMethod = "POST"
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 202,
              let previous = decode(data), previous.hasTab else { return }

        // WidgetKit asks for a new timeline once the intent returns.
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(650)
        while clock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(55)) }
            catch { return }
            if let current = await fetchSnapshot(timeout: 0.2),
               command.changedPlayback(from: previous, to: current) { return }
        }
    }
}

// MARK: - Interactive buttons

struct PlayPauseIntent: AppIntent {
    static var openAppWhenRun = false
    static var title: LocalizedStringResource = "Воспроизвести или поставить на паузу"
    func perform() async throws -> some IntentResult {
        await HostClient.send(.playPause)
        return .result()
    }
}

struct NextTrackIntent: AppIntent {
    static var openAppWhenRun = false
    static var title: LocalizedStringResource = "Следующий трек"
    func perform() async throws -> some IntentResult {
        await HostClient.send(.next)
        return .result()
    }
}

struct PreviousTrackIntent: AppIntent {
    static var openAppWhenRun = false
    static var title: LocalizedStringResource = "Предыдущий трек"
    func perform() async throws -> some IntentResult {
        await HostClient.send(.previous)
        return .result()
    }
}

// MARK: - Timeline

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let state: NowPlaying
    /// Resolved before the entry is created. A widget renders once, so an image fetched
    /// asynchronously *inside* the view (via `.task`) would never appear.
    var artwork: Image? = nil
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry {
        var demo = NowPlaying.empty
        demo.title = "Autumn Leaves"
        demo.artist = "Eddie Higgins Trio"
        demo.hasTab = true
        demo.duration = 274
        return NowPlayingEntry(date: Date(), state: demo)
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        Task {
            let state = await HostClient.fetchState()
            completion(NowPlayingEntry(date: Date(), state: state, artwork: await Self.artwork(state)))
        }
    }

    /// The host fetches artwork separately so a slow CDN cannot delay the timeline.
    static func artwork(_ state: NowPlaying) async -> Image? {
        guard !state.artworkURL.isEmpty else { return nil }
        var request = HostClient.makeRequest(Loopback.artworkURL, timeout: 0.25)
        request.setValue(state.artworkURL, forHTTPHeaderField: Loopback.artworkHeader)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 384
              ] as CFDictionary) else { return nil }
        return Image(decorative: bitmap, scale: 1).renderingMode(.original)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        Task {
            let state = await HostClient.fetchState()
            let entry = NowPlayingEntry(date: Date(), state: state, artwork: await Self.artwork(state))
            // The host pushes a reload whenever anything changes, so this is only a safety net
            // for the case where the host dies without telling anyone.
            let next = Date().addingTimeInterval(state.isPlaying ? 60 : 300)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }
}

// MARK: - Views

struct MusicWidgetView: View {
    var entry: NowPlayingEntry
    @Environment(\.widgetFamily) private var family

    private var state: NowPlaying { entry.state }

    var body: some View {
        Group {
            if state.hasTab {
                switch family {
                case .systemSmall: small
                default: medium
                }
            } else {
                unavailable
            }
        }
        // The system's default widget margins are generous on macOS and left the card looking
        // mostly empty. They're disabled on the configuration, so this is the real inset.
        .widgetURL(state.hasTab ? nil : Loopback.playURL)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .containerBackground(for: .widget) {
            if let artwork = entry.artwork {
                artwork
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 30, opaque: true)
                    .overlay(.black.opacity(0.30))
            } else {
                Color.black.opacity(0.22)
            }
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            artwork(size: 58)
            Text(state.title.isEmpty ? "—" : state.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(2)
            Text(state.artist)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 10) {
                Button(intent: PreviousTrackIntent()) { Image(systemName: "backward.fill") }
                Button(intent: PlayPauseIntent()) {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                }
                Button(intent: NextTrackIntent()) { Image(systemName: "forward.fill") }
            }
            .buttonStyle(.plain)
            .font(.system(size: 13, weight: .semibold))
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var medium: some View {
        // Explicit leading alignment: without it a row that ends up narrower than the widget
        // gets centred, and the artwork drifts inward instead of holding its left margin.
        HStack(alignment: .center, spacing: 12) {
            // Square, matched to the widget's height, so there is no dead space beside it.
            artworkFillingHeight
            VStack(alignment: .leading, spacing: 1) {
                Text(state.title.isEmpty ? "—" : state.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    // Without this the surrounding Spacers win the height negotiation and the
                    // title gets squeezed back to a single truncated line.
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                Text(state.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 2)
                progress
                Spacer(minLength: 2)

                HStack(spacing: 16) {
                    Button(intent: PreviousTrackIntent()) { Image(systemName: "backward.fill") }
                    Button(intent: PlayPauseIntent()) {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    Button(intent: NextTrackIntent()) { Image(systemName: "forward.fill") }
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A widget can't tick once a second, but `ProgressView(timerInterval:)` animates on its own
    /// between reloads, so the bar keeps moving without burning refreshes.
    @ViewBuilder
    private var progress: some View {
        if state.duration <= 0 {
            EmptyView()
        } else {
            let start = state.capturedAt.addingTimeInterval(-state.elapsed)
            let end = start.addingTimeInterval(state.duration)
            if state.isPlaying {
                ProgressView(timerInterval: start...end, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(.white)
            } else {
                ProgressView(value: min(state.elapsed / state.duration, 1))
                    .progressViewStyle(.linear)
                    .tint(.white.opacity(0.7))
            }
        }
    }

    private func artwork(size: CGFloat) -> some View {
        artworkImage(cornerRadius: size / 8)
            .frame(width: size, height: size)
    }

    /// Square, filling the height the family gives us.
    ///
    /// `Color.clear` is the sizing anchor on purpose: it has no intrinsic size, so the frame is
    /// identical whether or not the cover has loaded, and the artwork is drawn *into* that fixed
    /// box as an overlay. Sizing the box from the image instead makes the whole row jump when
    /// the image arrives — very visible with Apple Music, where the cover is fetched
    /// asynchronously and the first render has none.
    private var artworkFillingHeight: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .frame(maxHeight: .infinity)
            .overlay { artworkContent }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func artworkImage(cornerRadius: CGFloat) -> some View {
        GeometryReader { geometry in
            artworkContent
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    @ViewBuilder
    private var artworkContent: some View {
        if let artwork = entry.artwork {
            if #available(macOS 15.0, *) {
                artwork.resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFill()
            } else {
                artwork.resizable().scaledToFill()
            }
        } else {
            ZStack {
                Rectangle().fill(.white.opacity(0.12))
                Image(systemName: "music.note")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var unavailable: some View {
        VStack(spacing: 6) {
            Image(systemName: "play.fill")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.secondary)
            Text(state.statusNote.isEmpty ? "Включить Мою волну" : state.statusNote)
                .font(.system(size: 12, weight: .medium))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Entry point

@main
struct YandexMusicWidgetBundle: WidgetBundle {
    var body: some Widget { YandexMusicWidget() }
}

struct YandexMusicWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "YandexMusicWidget", provider: Provider()) { entry in
            MusicWidgetView(entry: entry)
        }
        .configurationDisplayName("Яндекс Музыка")
        .description("Моя волна, обложка и управление воспроизведением.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}
