import Foundation

/// The host fetches covers in the background. The extension only reads cached bytes.
final class ArtworkStore {
    private let cache = NSCache<NSString, NSData>()
    private var activeURL = ""
    private var request: URLSessionDataTask?
    private var requestID = UUID()
    private var retryAt = Date.distantPast
    var onChange: (() -> Void)?

    init() {
        cache.totalCostLimit = 12 * 1024 * 1024
        cache.countLimit = 24
    }

    func data(for url: String) -> Data? {
        cache.object(forKey: url as NSString).map { $0 as Data }
    }

    func observe(_ url: String) {
        if url != activeURL {
            request?.cancel()
            request = nil
            requestID = UUID()
            activeURL = url
            retryAt = .distantPast
        }
        guard request == nil, Date() >= retryAt, data(for: url) == nil,
              let source = URL(string: url), source.scheme == "https" else { return }
        let id = UUID()
        requestID = id
        request = URLSession.shared.dataTask(with: URLRequest(url: source, timeoutInterval: 5)) { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self, self.requestID == id else { return }
                self.request = nil
                self.retryAt = Date().addingTimeInterval(10)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let data, !data.isEmpty, data.count <= 2 * 1024 * 1024 else { return }
                self.cache.setObject(data as NSData, forKey: url as NSString, cost: data.count)
                self.onChange?()
            }
        }
        request?.resume()
    }
}
