import Foundation

struct AppUpdate: Decodable, Equatable, Sendable {
    static let feed = URL(string: "https://kevintobler.ch/files/updates/smbserver.json")!
    let version: String
    let build: Int
    let downloadURL: URL

    static func decode(_ data: Data) throws -> Self {
        let result = try JSONDecoder().decode(Self.self, from: data)
        let url = result.downloadURL
        guard result.version.wholeMatch(of: #/^[0-9]{1,9}(\.[0-9]{1,9}){1,2}$/#) != nil,
              result.build > 0, url.scheme == "https", let host = url.host?.lowercased(),
              host == "kevintobler.ch" || host.hasSuffix(".kevintobler.ch"),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              url.lastPathComponent == "SMBServer-\(result.version).dmg"
        else { throw URLError(.cannotParseResponse) }
        return result
    }

    func isNewer(than installed: String, build current: Int) -> Bool {
        func components(_ value: String) -> [Int] {
            let parts = value.split(separator: ".").compactMap { Int($0) }
            return parts.count == 2 ? parts + [0] : parts
        }
        let local = components(installed)
        let remote = components(version)
        return local == remote ? build > current : local.lexicographicallyPrecedes(remote)
    }

    static func fetch() async throws -> Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 25
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        let limit = 65536
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == feed, http.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try decode(data)
    }
}
