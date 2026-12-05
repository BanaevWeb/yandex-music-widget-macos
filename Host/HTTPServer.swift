import Foundation
import Network

final class HTTPServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "ym.http")
    var provideState: (() -> Data)?
    var provideArtwork: ((String) -> Data?)?
    var handleCommand: ((WidgetCommand) -> Void)?

    func start() {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Loopback.port)!)
        do {
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.stateUpdateHandler = { if case .failed(let error) = $0 { Log.write("HTTP: \(error)") } }
            listener.start(queue: queue)
            self.listener = listener
        } catch { Log.write("HTTP: \(error)") }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 3) { connection.cancel() }
        read(connection, accumulated: Data())
    }

    private func read(_ connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] chunk, _, complete, error in
            guard let self, error == nil else { connection.cancel(); return }
            let data = accumulated + (chunk ?? Data())
            guard data.count <= 8192 else { connection.cancel(); return }
            if let end = data.range(of: Data("\r\n\r\n".utf8)) {
                let response = self.respond(String(decoding: data[..<end.lowerBound], as: UTF8.self))
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            } else if complete { connection.cancel() }
            else { self.read(connection, accumulated: data) }
        }
    }

    private func respond(_ request: String) -> Data {
        let lines = request.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count == 3 else { return Self.reply("400 Bad Request") }
        let headers = lines.dropFirst().compactMap { line -> (String, String)? in
            guard let separator = line.firstIndex(of: ":") else { return nil }
            return (line[..<separator].lowercased(), line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces))
        }
        // The extra header forces web pages to preflight; this server never grants CORS.
        guard headers.contains(where: { $0 == ("host", "127.0.0.1:\(Loopback.port)") }),
              headers.contains(where: { $0 == (Loopback.header.lowercased(), "1") }),
              !headers.contains(where: { $0.0 == "origin" }) else { return Self.reply("403 Forbidden") }
        if parts[0] == "GET", parts[1] == "/state" {
            return Self.reply("200 OK", body: provideState?() ?? Data("{}".utf8))
        }
        if parts[0] == "GET", parts[1] == "/artwork",
           let url = headers.first(where: { $0.0 == Loopback.artworkHeader.lowercased() })?.1,
           let artwork = provideArtwork?(url) {
            return Self.reply("200 OK", body: artwork, contentType: "application/octet-stream")
        }
        if parts[0] == "POST", parts[1].hasPrefix("/cmd/"),
           let command = WidgetCommand(rawValue: String(parts[1].dropFirst(5))) {
            let previous = provideState?() ?? Data("{}".utf8)
            handleCommand?(command)
            return Self.reply("202 Accepted", body: previous)
        }
        return Self.reply("404 Not Found")
    }

    private static func reply(_ code: String, body: Data = Data(), contentType: String = "application/json") -> Data {
        Data("HTTP/1.1 \(code)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8) + body
    }
}
