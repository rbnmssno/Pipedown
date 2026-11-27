import AppKit

/// The pictures of sites, for the rows of tabs.
///
/// A picture is sent for as soon as a tab of its site is found playing, well before the menu is
/// opened, and is kept on disk, so the next time the site plays its picture is there at once.
final class Favicons {
    /// A picture arrived.
    var onLoad: (() -> Void)?
    private var pictures: [String: NSImage] = [:]
    private var asked: Set<String> = []
    private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app.pipedown.Pipedown").appendingPathComponent("Favicons")
    /// A kept picture older than this is fetched again, in case the site has changed it.
    private static let fresh: TimeInterval = 30 * 24 * 3600

    /// The picture of a site if it is here, in memory or kept from before; otherwise it is sent for
    /// at `address`, where the page says it is.
    func picture(of host: String, at address: String?) -> NSImage? {
        if let picture = pictures[host] { return picture }
        let file = folder?.appendingPathComponent(host.replacingOccurrences(of: #"[^A-Za-z0-9.-]"#, with: "_", options: .regularExpression))
        if let file, let data = try? Data(contentsOf: file), let picture = NSImage(data: data) {
            pictures[host] = picture
            let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).flatMap { $0 }
                .map { Date().timeIntervalSince($0) } ?? 0
            if age > Self.fresh { fetch(host, address, into: file) }
            return picture
        }
        fetch(host, address, into: file)
        return nil
    }

    private func fetch(_ host: String, _ address: String?, into file: URL?) {
        guard let address, !asked.contains(host), let url = URL(string: address), ["https", "http", "data"].contains(url.scheme ?? "") else { return }
        asked.insert(host)
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let data, data.count < 1_000_000, let picture = NSImage(data: data), picture.size.width > 0 else { return }
            if let file {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
            DispatchQueue.main.async {
                self?.pictures[host] = picture
                self?.onLoad?()
            }
        }.resume()
    }
}
