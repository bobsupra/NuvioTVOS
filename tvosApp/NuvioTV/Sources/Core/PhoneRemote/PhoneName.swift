import Foundation
import dnssd

/// Names for this Apple TV in the home network. The router may give it another address any day; the
/// names stay, and with them the page saved on a phone.
final class PhoneName {
    let name: String, address: String
    private var service: DNSServiceRef?

    /// The page makes the same ones out of its link: one for its own address, such as `nuvio-ab12cd34.local`,
    /// and one for the direct connection, where Safari takes only a UUID.
    static func hosts(for name: String) -> [String] {
        let hex = name.utf8.prefix(8).map { String(format: "%02x", $0) }.joined()
        func part(_ from: Int, _ count: Int) -> String { String(hex.dropFirst(from).prefix(count)) }
        return ["nuvio-\(name).local", "\(part(0, 8))-\(part(8, 4))-4\(part(12, 3))-8\(part(15, 1))00-006e7576696f.local"]
    }

    /// Nil when the network has no place for names. Then the phone goes by the address alone.
    init?(_ name: String, address: String) {
        self.name = name
        self.address = address
        var number = in_addr()
        guard inet_pton(AF_INET, address, &number) == 1, DNSServiceCreateConnection(&service) == kDNSServiceErr_NoError else { return nil }
        DNSServiceSetDispatchQueue(service, .main)
        for host in Self.hosts(for: name) {
            var record: DNSRecordRef?
            let error = DNSServiceRegisterRecord(
                service, &record, DNSServiceFlags(kDNSServiceFlagsUnique), 0, host, UInt16(kDNSServiceType_A), UInt16(kDNSServiceClass_IN),
                UInt16(MemoryLayout<in_addr>.size), &number, 0, { _, _, _, error, _ in if error != kDNSServiceErr_NoError { phoneLog.error("no name: \(error)") } }, nil)
            guard error == kDNSServiceErr_NoError else {
                phoneLog.error("no name: \(error)")
                DNSServiceRefDeallocate(service)
                service = nil
                return nil
            }
        }
    }

    deinit { if let service { DNSServiceRefDeallocate(service) } }
}
