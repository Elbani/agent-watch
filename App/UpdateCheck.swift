import Foundation

/// Asks GitHub once a day whether there is a newer version. It only reads the public list of releases.
enum UpdateCheck {
    struct Release: Equatable {
        let version: String
        let page: URL
    }

    private static let latest = URL(string: "https://api.github.com/repos/Elbani/agent-watch/releases/latest")!
    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    /// Throws if GitHub can't be reached, and returns nil if this is the newest version.
    static func newer(than version: String = current) async throws -> Release? {
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: latest)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return release(in: data, newerThan: version)
    }

    static func release(in data: Data, newerThan version: String) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = json["tag_name"] as? String,
              let page = page(json["html_url"] as? String) else { return nil }
        let found = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return isNewer(found, than: version) ? Release(version: found, page: page) : nil
    }

    /// Only pages on GitHub are ever opened.
    static func page(_ link: String?) -> URL? {
        guard let url = link.flatMap(URL.init), url.scheme == "https", url.host() == "github.com" else { return nil }
        return url
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int]? {
            let numbers = s.split(separator: ".").map { Int($0) }
            return numbers.isEmpty || numbers.contains(nil) ? nil : numbers.compactMap { $0 }
        }
        guard var a = parts(a), var b = parts(b) else { return false }
        while a.count < b.count { a.append(0) }
        while b.count < a.count { b.append(0) }
        return b.lexicographicallyPrecedes(a)
    }
}
