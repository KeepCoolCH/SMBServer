import Foundation

struct Share: Identifiable, Codable {
    enum Access: String, Codable {
        case readOnly, readWrite
    }

    struct Grant: Identifiable, Codable {
        let name: String
        var access: Access = .readWrite
        var id: String { name.lowercased() }
    }

    var id = UUID()
    var name: String
    var path: String
    var backups = false
    var quota = 500
    var grants: [Grant] = []

    var hasReaders: Bool { grants.contains { $0.access == .readOnly } }

    init(name: String, path: String) {
        self.name = name
        self.path = path
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, path, backups, quota, grants, users, readOnly
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = try data.decode(UUID.self, forKey: .id)
        name = try data.decode(String.self, forKey: .name)
        path = try data.decode(String.self, forKey: .path)
        backups = try data.decode(Bool.self, forKey: .backups)
        quota = try data.decode(Int.self, forKey: .quota)
        if data.contains(.grants) {
            grants = try data.decode([Grant].self, forKey: .grants)
        } else {
            let readOnly = try data.decode(Bool.self, forKey: .readOnly)
            let access: Access = readOnly && !backups ? .readOnly : .readWrite
            let names = try data.decode(String.self, forKey: .users)
            var seen = Set<String>()
            grants = names.split(separator: " ").compactMap {
                seen.insert($0.lowercased()).inserted ? Grant(name: String($0), access: access) : nil
            }
        }
        guard Set(grants.map(\.id)).count == grants.count else {
            throw DecodingError.dataCorruptedError(forKey: .grants, in: data, debugDescription: "Duplicate account")
        }
    }

    func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: CodingKeys.self)
        try data.encode(id, forKey: .id)
        try data.encode(name, forKey: .name)
        try data.encode(path, forKey: .path)
        try data.encode(backups, forKey: .backups)
        try data.encode(quota, forKey: .quota)
        try data.encode(grants, forKey: .grants)
        try data.encode(grants.map(\.name).joined(separator: " "), forKey: .users)
        try data.encode(hasReaders, forKey: .readOnly)
    }

    mutating func removeAccount(_ name: String) {
        grants.removeAll { $0.id == name.lowercased() }
    }

    var permissionLines: [String] {
        var lines = ["    valid users = " + grants.map(\.id).joined(separator: " "), "    read only = yes"]
        for (access, key) in [(Access.readOnly, "read list"), (.readWrite, "write list")] {
            let names = grants.filter { $0.access == access }.map(\.id)
            if !names.isEmpty { lines.append("    " + key + " = " + names.joined(separator: " ")) }
        }
        return lines
    }
}
