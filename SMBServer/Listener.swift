import AppKit
import ServiceManagement
import Security

@objc protocol ListenerRequest {
    func openSocket(_ address: UInt32, reply: @escaping (FileHandle?, Int32) -> Void)
}

final class SocketProvider: NSObject, NSXPCListenerDelegate, ListenerRequest {
    static let name = "com.smbserver.app.listener"
    static let requirement = "anchor apple generic and identifier \"com.smbserver.app\" and certificate leaf[subject.OU] = \"RYPSKH8HG5\""
    private let owner: uid_t
    private var updateMonitor: Timer?
    private let listener = NSXPCListener(machServiceName: name)

    init(owner: uid_t) {
        self.owner = owner
        super.init()
        listener.delegate = self
        listener.setConnectionCodeSigningRequirement(Self.requirement)
        listener.resume()
        watchExecutable()
    }

    private func watchExecutable() {
        guard let path = Bundle.main.executablePath else { return }
        var info = stat()
        guard stat(path, &info) == 0 else { return }
        let original = info.st_ino
        updateMonitor = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            var current = stat()
            if stat(path, &current) != 0 || current.st_ino != original { exit(0) }
        }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == owner else { return false }
        connection.exportedInterface = NSXPCInterface(with: ListenerRequest.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func openSocket(_ address: UInt32, reply: @escaping (FileHandle?, Int32) -> Void) {
        do {
            let socket = try Self.bindSocket(address, port: 445)
            reply(FileHandle(fileDescriptor: socket, closeOnDealloc: true), 0)
        } catch {
            reply(nil, Int32((error as NSError).code))
        }
    }

    static func bindSocket(_ ip: UInt32, port: UInt16) throws -> Int32 {
        var address = sockaddr_in()
        address.sin_addr.s_addr = ip
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var flag: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &flag, 4)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0, Darwin.listen(fd, 64) == 0 else {
            let code = errno
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        return fd
    }

    private static func connect() -> NSXPCConnection {
        let connection = NSXPCConnection(machServiceName: name, options: .privileged)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: ListenerRequest.self)
        connection.resume()
        return connection
    }

    @MainActor
    static func requestSocket(_ address: UInt32, deadline: ContinuousClock.Instant) async throws -> Int32 {
        let connection = connect()
        defer { connection.invalidate() }
        let (responses, reply) = AsyncThrowingStream<FileHandle, Error>.makeStream()
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            let failure = ServerFailure("SMB helper connection failed (%@). %@", String((error as NSError).code), error.localizedDescription)
            reply.finish(throwing: failure)
        }
        guard let listener = proxy as? ListenerRequest else {
            throw ServerFailure("The SMB helper is unavailable. Check Login Items in System Settings.")
        }
        let watchdog = Task {
            while !Task.isCancelled {
                if Storage.stopRequested {
                    reply.finish(throwing: CancellationError())
                    return
                }
                if ContinuousClock.now >= deadline {
                    reply.finish(throwing: ServerFailure("The SMB helper did not respond within 10 seconds. Try setting up the helper again."))
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        defer { watchdog.cancel() }
        listener.openSocket(address) { handle, code in
            guard let handle else {
                reply.finish(throwing: NSError(domain: NSPOSIXErrorDomain, code: Int(code)))
                return
            }
            reply.yield(handle)
            reply.finish()
        }
        for try await result in responses {
            let fd = dup(result.fileDescriptor)
            guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            return fd
        }
        throw CancellationError()
    }
}

@MainActor
enum Startup {
    static let service = SMAppService.daemon(plistName: SocketProvider.name + ".plist")
    static var enabled: Bool { FileManager.default.fileExists(atPath: Storage.file("autostart").path) }

    static func shouldStartAtBoot() -> Bool {
        var buffer = [CChar](repeating: 0, count: 64)
        var size = buffer.count
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return enabled }
        let stamp = String(cString: buffer)
        if (try? Storage.load(String.self, from: "lastBoot")) == stamp { return false }
        try? Storage.save(stamp, as: "lastBoot")
        return enabled
    }

    private static func signingIdentity() throws -> Data {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else {
            throw ServerFailure("Could not verify the SMBServer signing identity.")
        }
        return SecCertificateCopyData(leaf) as Data
    }

    private static var registering = false

    static func prepare(repair: Bool = false) async throws {
        guard !registering else { throw ServerFailure("The SMB helper is unavailable. Check Login Items in System Settings.") }
        registering = true
        defer { registering = false }
        let identity = try signingIdentity()
        let previous = UserDefaults.standard.data(forKey: "helperSigningIdentity")
        let replace = service.status == .enabled && !Storage.running && (repair || previous != identity)
        if replace {
            try await service.unregister()
        }
        if replace || service.status == .notRegistered || service.status == .notFound {
            for attempt in 0...2 {
                do {
                    try service.register()
                    break
                } catch {
                    if service.status == .requiresApproval { break }
                    guard replace, attempt < 2 else {
                        throw ServerFailure("SMB helper connection failed (%@). %@", String((error as NSError).code), error.localizedDescription)
                    }
                    try await Task.sleep(for: .milliseconds(attempt == 0 ? 500 : 1500))
                }
            }
            UserDefaults.standard.set(identity, forKey: "helperSigningIdentity")
        }
        if service.status == .notFound || service.status == .notRegistered {
            throw ServerFailure("macOS could not register the SMB helper. Open SMBServer from Applications.")
        }
        guard service.status == .enabled else {
            SMAppService.openSystemSettingsLoginItems()
            throw ServerFailure("Approve SMBServer in Login Items, then try again.")
        }
    }

    static func set(_ enabled: Bool) async throws {
        if enabled {
            try await prepare()
            try Storage.save(true, as: "autostart")
        } else if self.enabled {
            try FileManager.default.removeItem(at: Storage.file("autostart"))
        }
    }
}
