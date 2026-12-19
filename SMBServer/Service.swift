import Foundation

struct Report: Codable {
    var message = "stopped"
    var port: UInt16?
    var failure: ServerFailure?
    var englishMessage: String?
    var clients: [String] = []
    var received = 0
    var sent = 0
    var timestamp = Date()
}

enum Storage {
    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SMBServer")
    static func file(_ name: String) -> URL { root.appendingPathComponent(name) }

    static func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    }

    static func save<T: Encodable>(_ value: T, as name: String) throws {
        try prepare()
        try JSONEncoder().encode(value).write(to: file(name), options: .atomic)
    }

    static func load<T: Decodable>(_ type: T.Type, from name: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: file(name)))
    }

    static var stopRequested: Bool { FileManager.default.fileExists(atPath: file("stop").path) }

    static var running: Bool {
        let fd = open(file("lock").path, O_RDWR)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0
    }
}

@MainActor
final class Service {
    private let samba = Samba()
    private var bonjour: Bonjour?

    func run() async {
        umask(0o077)
        signal(SIGPIPE, SIG_IGN)
        do {
            try Storage.prepare()
            let fd = open(Storage.file("lock").path, O_CREAT | O_RDWR, 0o600)
            guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { exit(1) }
            if !CommandLine.arguments.contains("--from-app") {
                try? FileManager.default.removeItem(at: Storage.file("stop"))
            }
            if Storage.stopRequested { throw CancellationError() }
            try Storage.save(Report(message: "starting"), as: "status")
            let settings = try Storage.load(Settings.self, from: "server")
            for share in settings.shares {
                let url = URL(fileURLWithPath: share.path).resolvingSymlinksInPath()
                guard !Storage.root.path.hasPrefix(url.path + "/"), url.path != "/", url != Storage.root,
                      !url.path.hasPrefix(Storage.root.path), FileManager.default.isReadableFile(atPath: url.path)
                else { throw ServerFailure("Folder locked or unavailable · %@", url.path) }
            }
            try await samba.start(settings: settings)
            let backups = settings.shares.filter(\.backups).map(\.name)
            while !Storage.stopRequested {
                guard samba.running else {
                    throw ServerFailure("Samba is not responding. %@", samba.diagnostic)
                }
                if bonjour?.name != Bonjour.localName {
                    bonjour = Bonjour(interfaces: settings.interfaces, port: settings.port, backups: backups)
                }
                let report = samba.report(port: settings.port)
                try Storage.save(report, as: "status")
                try await Task.sleep(for: .seconds(1))
            }
            bonjour = nil
            await samba.stop()
            try Storage.save(Report(), as: "status")
            exit(0)
        } catch {
            bonjour = nil
            await samba.stop()
            if error is CancellationError || Storage.stopRequested {
                try? Storage.save(Report(), as: "status")
                exit(0)
            }
            try? Storage.save(Report(message: error.localizedDescription, failure: error as? ServerFailure), as: "status")
            exit(1)
        }
    }
}
