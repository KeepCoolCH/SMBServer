import Foundation
import dnssd
import SystemConfiguration

final class Bonjour {
    static var localName: String {
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty {
            return name
        }
        return ProcessInfo.processInfo.hostName.components(separatedBy: ".")[0]
    }

    let name = Bonjour.localName
    private var registrations: [DNSServiceRef] = []

    @MainActor init(interfaces: Set<String>, port: UInt16, backups: [String]) {
        let indexes: [UInt32]
        if interfaces.isEmpty {
            indexes = [UInt32(kDNSServiceInterfaceIndexAny)]
        } else {
            indexes = interfaces.sorted().compactMap { name in
                guard name != "lo0", (try? Bridge.addresses(for: [name])) != nil else { return nil }
                let index = if_nametoindex(name)
                return index == 0 ? nil : index
            }
        }

        var records = ["sys": Data("waMa=0,adVF=0x100".utf8)]
        for (index, name) in backups.enumerated() {
            records["dk\(index)"] = Data("adVN=\(name),adVF=0x82".utf8)
        }
        for index in indexes {
            register("_smb._tcp", port: port, index: index)
            if !backups.isEmpty {
                register("_adisk._tcp", port: 9, index: index, txt: NetService.data(fromTXTRecord: records))
            }
        }
    }

    private func register(_ type: String, port: UInt16, index: UInt32, txt: Data = Data()) {
        var ref: DNSServiceRef?
        let result = txt.withUnsafeBytes { bytes in
            DNSServiceRegister(&ref, 0, index, name, type, "local.", nil, port.bigEndian,
                               UInt16(bytes.count), bytes.baseAddress, { _, _, error, _, _, _, _ in
                if error != 0 { NSLog("Bonjour registration failed: %d", error) }
            }, nil)
        }
        guard result == 0, let ref else {
            NSLog("Bonjour registration failed for %@: %d", type, result)
            return
        }
        let status = DNSServiceSetDispatchQueue(ref, .main)
        guard status == 0 else {
            DNSServiceRefDeallocate(ref)
            NSLog("Bonjour dispatch failed for %@: %d", type, status)
            return
        }
        registrations.append(ref)
    }

    deinit {
        for ref in registrations { DNSServiceRefDeallocate(ref) }
    }
}
