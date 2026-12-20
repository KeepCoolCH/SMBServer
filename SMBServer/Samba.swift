import Foundation

final class Samba {
    static var directory: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Samba")
    }

    private struct Sample {
        let ip: String
        let received: Int
        let sent: Int
        let time: TimeInterval
    }

    private var stats: Int32 = -1
    private var samples: [String: Sample] = [:]
    private var pid: pid_t = 0
    private let input = Pipe()

    static func accountDigest(password: String) async throws -> String {
        try await Task.detached {
            let process = Process()
            let input = Pipe()
            let output = Pipe()
            process.executableURL = directory.appendingPathComponent("smbpasswd")
            process.arguments = ["--smbserver-password"]
            process.environment = ["LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: Data((password + "\n").utf8))
            try input.fileHandleForWriting.close()
            let digest = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, digest.count == 16 else {
                throw ServerFailure("Samba could not save the password.")
            }
            return digest.map { String(format: "%02X", $0) }.joined()
        }.value
    }

    @MainActor
    func start(settings: Settings) async throws {
        let config = try settings.configuration(native: true)
        let credentials = try Storage.load([String: String].self, from: "users")
        let names = credentials.keys.sorted()
        let entries = try names.enumerated().map { index, name in
            guard name.wholeMatch(of: /^[A-Za-z][A-Za-z0-9_]{0,30}$/) != nil,
                  let digest = credentials[name], digest.wholeMatch(of: /^[A-Fa-f0-9]{32}$/) != nil else {
                throw ServerFailure("Samba could not save the password.")
            }
            return "\(name.lowercased()):\(100000 + index):XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX:\(digest):[U          ]:LCT-00000001:\n"
        }
        for folder in ["locks", "state", "private", "pid", "cache", "rpc"] {
            try FileManager.default.createDirectory(at: Storage.file(folder), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        try entries.joined().write(to: Storage.file("private/passdb"), atomically: true, encoding: .utf8)
        try config.write(to: Storage.file("smb.conf"), atomically: true, encoding: .utf8)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        let listeners = try await Bridge.listeners(for: settings, deadline: deadline)
        defer { for fd in listeners { close(fd) } }
        if Storage.stopRequested { throw CancellationError() }
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &pair) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        stats = pair[0]
        defer { close(pair[1]) }
        let descriptors = listeners + [pair[1]]
        let environment = [
            "SMBSERVER_STATS=\(3 + listeners.count)",
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG=en_US.UTF-8",
            "HOME=\(FileManager.default.homeDirectoryForCurrentUser.path)",
            "SMBSERVER_LOGFILEBASE=\(Storage.root.path)",
            "SMBSERVER_MODULES=\(Self.directory.path)/modules",
            "SMBSERVER_SAMBA_LIBEXECDIR=\(Self.directory.path)",
            "SMBSERVER_ACCOUNTS=\(names.map { $0.lowercased() }.joined(separator: ","))",
            "SMBSERVER_LISTENERS=\(listeners.count)"
        ]
        var values = environment.map { strdup($0) } + [nil]
        defer { values.forEach { free($0) } }
        let result = spawnSamba(Self.directory.appendingPathComponent("smbd").path,
                                Storage.file("smb.conf").path, Storage.file("smbd.log").path,
                                descriptors, Int32(descriptors.count), input.fileHandleForReading.fileDescriptor,
                                &values, &pid)
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(result)) }
        try input.fileHandleForReading.close()
        while ContinuousClock.now < deadline {
            if Storage.stopRequested { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(100))
            if !running { break }
            if nextMessage() == "ready" { return }
        }
        throw ServerFailure("Samba failed to start. %@", diagnostic)
    }

    private func nextMessage() -> String? {
        var buffer = [UInt8](repeating: 0, count: 128)
        let length = recv(stats, &buffer, buffer.count, MSG_DONTWAIT)
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(length), as: UTF8.self)
    }

    private var lastSampleTime = ProcessInfo.processInfo.systemUptime

    func report(port: UInt16) -> Report {
        let now = ProcessInfo.processInfo.systemUptime
        let interval = max(0.1, now - lastSampleTime)
        lastSampleTime = now
        var incoming = 0
        var outgoing = 0
        while let message = nextMessage() {
            let fields = message.split(separator: " ")
            guard fields.count == 4, let rx = Int(fields[2]), let tx = Int(fields[3]) else { continue }
            let key = "\(fields[0]):\(fields[1])"
            incoming += max(0, rx - (samples[key]?.received ?? 0))
            outgoing += max(0, tx - (samples[key]?.sent ?? 0))
            samples[key] = Sample(ip: String(fields[0]), received: rx, sent: tx, time: now)
        }
        samples = samples.filter { now - $0.value.time < 2 }
        return Report(message: "running", port: port, clients: Set(samples.values.map(\.ip)).sorted(),
                      received: Int(Double(incoming) / interval), sent: Int(Double(outgoing) / interval))
    }

    var diagnostic: String {
        guard let data = try? Data(contentsOf: Storage.file("smbd.log")) else { return "" }
        return String(decoding: data.suffix(800), as: UTF8.self)
    }

    var running: Bool {
        guard pid > 0 else { return false }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid || (result < 0 && errno == ECHILD) { pid = 0 }
        return pid > 0
    }

    func stop() async {
        if stats >= 0 {
            close(stats)
            stats = -1
        }
        try? input.fileHandleForWriting.close()
        guard running else { return }
        kill(pid, SIGTERM)
        for _ in 0..<50 {
            if !running { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if running {
            kill(-pid, SIGKILL)
            waitpid(pid, nil, 0)
            pid = 0
        }
    }
}
