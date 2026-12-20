import Foundation
import IOKit

enum Bridge {
    static func addresses(for interfaces: Set<String>) throws -> [sockaddr_in] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { throw ServerFailure("Network unavailable") }
        defer { freeifaddrs(list) }
        var addresses: [sockaddr_in] = []
        do {
            var cursor = list
            while let item = cursor?.pointee {
                cursor = item.ifa_next
                guard item.ifa_flags & UInt32(IFF_UP) != 0, interfaces.isEmpty || interfaces.contains(String(cString: item.ifa_name)),
                      let address = item.ifa_addr, address.pointee.sa_family == AF_INET else { continue }
                addresses.append(UnsafeRawPointer(address).load(as: sockaddr_in.self))
            }
        }
        guard !addresses.isEmpty else { throw ServerFailure("None of the selected interfaces has an IPv4 address.") }
        return addresses
    }

    static func ipv4Addresses(for interfaces: Set<String>) throws -> [String] {
        var seen = Set<String>()
        return try addresses(for: interfaces).compactMap { address in
            var ip = address.sin_addr
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &ip, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            let value = String(cString: buffer)
            guard value != "0.0.0.0", seen.insert(value).inserted else { return nil }
            return value
        }
    }

    static func sambaInterfaces(for interfaces: Set<String>) throws -> String {
        let entries = interfaces.sorted().compactMap { name -> String? in
            guard name.wholeMatch(of: /^[A-Za-z][A-Za-z0-9_.-]*$/) != nil,
                  (try? addresses(for: [name])) != nil else { return nil }
            let index = if_nametoindex(name)
            guard index != 0 else { return nil }
            var options = ["if_index=\(index)"]
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name))
            if service != 0 {
                defer { IOObjectRelease(service) }
                let flags = UInt32(kIORegistryIterateRecursively | kIORegistryIterateParents)
                if let speed = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "IOLinkSpeed" as CFString,
                                                              kCFAllocatorDefault, flags) as? NSNumber,
                   speed.int64Value > 0, speed.uint64Value != UInt32.max {
                    options.append("speed=\(speed.uint64Value)")
                }
            }
            return "\"\(name);\(options.joined(separator: ","))\""
        }
        guard !entries.isEmpty else { throw ServerFailure("None of the selected interfaces has an IPv4 address.") }
        return entries.joined(separator: " ")
    }

    @MainActor
    static func listeners(for settings: Settings, deadline: ContinuousClock.Instant) async throws -> [Int32] {
        let addresses = settings.interfaces.isEmpty ? [sockaddr_in()] : try addresses(for: settings.interfaces)
        var listeners: [Int32] = []
        do {
            for ip in Set(addresses.map { $0.sin_addr.s_addr }) {
                let fd = try settings.port == 445
                    ? await SocketProvider.requestSocket(ip, deadline: deadline)
                    : SocketProvider.bindSocket(ip, port: settings.port)
                listeners.append(fd)
            }
            return listeners
        } catch {
            for fd in listeners { close(fd) }
            if error is CancellationError { throw error }
            if let failure = error as? ServerFailure { throw failure }
            throw ServerFailure("Port %@ · %@. Check macOS File Sharing.", String(settings.port), error.localizedDescription)
        }
    }
}
