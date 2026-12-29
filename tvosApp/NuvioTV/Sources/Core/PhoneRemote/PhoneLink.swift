// A web page on a phone talks straight to the Apple TV over a WebRTC data channel: the only
// connection a page from https may open to a device in the home network. Nothing leaves the network.
import CryptoKit
import Foundation
import Network
import Security
import os

let phoneLog = Logger(subsystem: "com.pyksel.nuviotvos", category: "phone")

extension Data {
    fileprivate func u16(_ i: Int) -> Int { Int(self[startIndex + i]) << 8 | Int(self[startIndex + i + 1]) }
    fileprivate func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) << 16 | UInt32(u16(i + 2)) }
    fileprivate mutating func put16(_ v: Int) {
        append(UInt8(v >> 8 & 255))
        append(UInt8(v & 255))
    }
    fileprivate mutating func put32(_ v: UInt32) {
        put16(Int(v >> 16))
        put16(Int(v & 0xffff))
    }
}

private func crc(_ d: Data, _ poly: UInt32) -> UInt32 {
    var c = ~UInt32(0)
    for b in d {
        c ^= UInt32(b)
        for _ in 0..<8 { c = c & 1 == 1 ? c >> 1 ^ poly : c >> 1 }
    }
    return ~c
}

/// Just enough SCTP (RFC 9260) for the one data channel the page opens itself. Apple's DTLS carries it;
/// the page names the channel's number itself, so there is nothing else to agree on.
final class PhoneChannel {
    let c: NWConnection, mine = UInt32.random(in: 1 ... .max)
    private var theirs: UInt32 = 0, tsn: UInt32 = 1, open = false
    /// The last number up to which everything has come, and those that came ahead of it.
    private var cum: UInt32 = 0, ahead: Set<UInt32> = []
    /// Sent and not confirmed yet, with how many times it was sent again.
    private var waiting: [UInt32: (Data, Int)] = [:]
    /// What this phone knows already.
    var told: [String: Data] = [:]
    /// The page has said the password in here. Its checks on the way are signed with it, but anybody who picked one up could send it again.
    var trusted = false
    var message: (Data) -> Void = { _ in }, closed: () -> Void = {}

    init(_ c: NWConnection) {
        self.c = c
        c.stateUpdateHandler = { [weak self] s in
            if case .failed(let e) = s {
                phoneLog.error("dtls \(e.localizedDescription, privacy: .public)")
                self?.closed()
            }
        }
        c.start(queue: .main)
        next()
    }

    private func next() {
        c.receiveMessage { [weak self] d, _, _, e in
            if let d, d.count >= 12 { self?.packet(d) }
            if e == nil { self?.next() }
        }
    }

    private func send(_ chunk: Data) {
        var p = Data()
        p.put16(5000)
        p.put16(5000)
        p.put32(theirs)
        p.put32(0)
        p += chunk
        while p.count % 4 != 0 { p.append(0) }
        let s = crc(p, 0x82F6_3B78)
        for i in 0..<4 { p[8 + i] = UInt8(s >> (8 * UInt32(i)) & 255) }
        c.send(content: p, completion: .idempotent)
    }

    private func chunk(_ t: UInt8, _ body: Data, _ flags: UInt8 = 0) -> Data {
        var d = Data([t, flags])
        d.put16(4 + body.count)
        return d + body
    }

    /// A packet holds little over a kilobyte; a longer message goes in parts, the phone's browser joins them.
    static func parts(_ all: Data, of size: Int = 1100) -> [(UInt8, Data)] {
        stride(from: 0, to: max(all.count, 1), by: size).map { (($0 == 0 ? 6 : 4) | ($0 + size >= all.count ? 1 : 0), Data(all.dropFirst($0).prefix(size))) }
    }

    func say(_ text: String) {
        guard open else { return }
        for (flags, part) in Self.parts(Data(text.utf8)) {
            var b = Data()
            b.put32(tsn)
            b.put16(0)
            b.put16(0)
            b.put32(51)
            b += part
            waiting[tsn] = (chunk(0, b, flags), 0)
            send(waiting[tsn]!.0)
            tsn &+= 1
        }
    }

    func again() {
        for (k, v) in waiting {
            if v.1 > 8 {
                waiting[k] = nil
                // It hasn't come, so the phone doesn't know it.
                told = [:]
            } else {
                waiting[k]!.1 += 1
                send(v.0)
            }
        }
    }

    private func packet(_ p: Data) {
        var i = 12
        var ack = false
        while i + 4 <= p.count {
            let t = p[p.startIndex + i]
            let f = p[p.startIndex + i + 1]
            let n = p.u16(i + 2)
            guard n >= 4, i + n <= p.count else { break }
            let b = Data(p.subdata(in: p.startIndex + i + 4..<p.startIndex + i + n))
            switch t {
            case 1 where b.count >= 16:  // INIT
                theirs = b.u32(0)
                cum = b.u32(12) &- 1
                ahead = []
                var a = Data()
                a.put32(mine)
                a.put32(1 << 20)
                a.put16(16)
                a.put16(16)
                a.put32(tsn)
                a.put16(7)
                a.put16(8)
                a.put32(0xC00C1E)
                send(chunk(2, a))
            case 10:  // COOKIE ECHO
                send(chunk(11, Data()))
                open = true
            case 4: send(chunk(5, b))  // HEARTBEAT
            case 3 where b.count >= 12:  // SACK
                let to = b.u32(0)
                let gaps = (0..<min(b.u16(8), (b.count - 12) / 4)).map { b.u16(12 + $0 * 4)...max(b.u16(12 + $0 * 4), b.u16(14 + $0 * 4)) }
                waiting = waiting.filter {
                    let past = Int(Int32(bitPattern: $0.key &- to))
                    return past > 0 && !gaps.contains { $0.contains(past) }
                }
            case 0 where b.count > 12:  // DATA
                ack = true
                let k = b.u32(0)
                guard Int32(bitPattern: k &- cum) > 0, !ahead.contains(k) else { break }
                if b.u16(4) == 0, f & 3 == 3 { message(Data(b.dropFirst(12))) }
                ahead.insert(k)
                while ahead.remove(cum &+ 1) != nil { cum = cum &+ 1 }
            case 6, 7: closed()  // ABORT, SHUTDOWN
            default: break
            }
            i += (n + 3) / 4 * 4
        }
        if ack {
            // What came after a hole is named, so only the hole is sent again.
            var gaps: [(Int, Int)] = []
            for o in ahead.map({ Int($0 &- cum) }).sorted().prefix(200) {
                if let l = gaps.last, l.1 + 1 == o { gaps[gaps.count - 1].1 = o } else { gaps.append((o, o)) }
            }
            var a = Data()
            a.put32(cum)
            a.put32(1 << 20)
            a.put16(gaps.count)
            a.put16(0)
            for g in gaps {
                a.put16(g.0)
                a.put16(g.1)
            }
            send(chunk(3, a))
        }
    }
}

/// The one UDP port the phone sees: answers its checks when they carry our password, passes the rest to Apple's DTLS on this machine.
final class PhoneLink {
    static let port: UInt16 = 47817, inner: UInt16 = 47818
    let name: String, password: String, print256: String
    var made: (PhoneChannel) -> Void = { _ in }, quiet: () -> Void = {}, failed: (Error) -> Void = { _ in }
    private let s: Int32
    private var source: DispatchSourceRead?, dtls: NWListener?, timer: Timer?
    private var inside: [String: NWConnection] = [:], known: [String: Date] = [:]
    /// The newest last. A page that went away says nothing, so the oldest go when there are too many.
    private var channels: [PhoneChannel] = []

    init() throws {
        // Kept, so that a page saved on the phone's Home Screen goes on working.
        func kept(_ key: String, _ count: Int) -> String {
            let key = "nuvio.tv.phoneRemote.\(key)"
            if let value = UserDefaults.standard.string(forKey: key) { return value }
            let letters = Array("abcdefghijkmnpqrstuvwxyz23456789")
            let value = String((0..<count).map { _ in letters.randomElement()! })
            UserDefaults.standard.set(value, forKey: key)
            return value
        }
        name = kept("name", 8)
        password = kept("password", 26)
        let id = try PhoneIdentity.load()
        var cert: SecCertificate?
        SecIdentityCopyCertificate(id, &cert)
        guard let cert else { throw PhoneIdentity.Failure.noCertificate }
        print256 = SHA256.hash(data: SecCertificateCopyData(cert) as Data).map { String(format: "%02X", $0) }.joined()
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(id)!)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .DTLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .DTLSv12)
        let p = NWParameters(dtls: tls, udp: .init())
        p.requiredInterfaceType = .loopback
        p.allowLocalEndpointReuse = true
        dtls = try NWListener(using: p, on: NWEndpoint.Port(rawValue: Self.inner)!)
        // Only now: nothing above would close it again.
        s = socket(AF_INET, SOCK_DGRAM, 0)
        dtls!.newConnectionHandler = { [weak self] c in
            guard let self else {
                c.cancel()
                return
            }
            let n = PhoneChannel(c)
            channels.append(n)
            if channels.count > 4 { channels.removeFirst().c.cancel() }
            made(n)
        }
        dtls!.stateUpdateHandler = { [weak self] in if case .failed(let e) = $0 { self?.failed(e) } }
        dtls!.start(queue: .main)
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        var me = sockaddr_in()
        me.sin_family = sa_family_t(AF_INET)
        me.sin_port = Self.port.bigEndian
        let b = withUnsafePointer(to: &me) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, 16) } }
        if b != 0 {
            let why = errno
            close(s)
            dtls?.cancel()
            throw PhoneIdentity.Failure.portTaken(why)
        }
        source = DispatchSource.makeReadSource(fileDescriptor: s, queue: .main)
        source!.setEventHandler { [weak self] in self?.read() }
        source!.setCancelHandler { [s] in close(s) }
        source!.resume()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, !self.known.isEmpty else { return }
            for (k, t) in self.known where -t.timeIntervalSinceNow > 12 {
                self.known[k] = nil
                self.inside.removeValue(forKey: k)?.cancel()
            }
            if self.known.isEmpty { self.quiet() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        source?.cancel()
        source = nil
        dtls?.cancel()
        dtls = nil
        for c in inside.values { c.cancel() }
        for n in channels { n.c.cancel() }
        inside = [:]
        known = [:]
        channels = []
    }

    /// Every phone has to scan the code again.
    static func forget() {
        for key in ["name", "password"] { UserDefaults.standard.removeObject(forKey: "nuvio.tv.phoneRemote.\(key)") }
    }

    /// Sends once more what the phones haven't confirmed.
    func again() { for channel in channels { channel.again() } }

    func hash(address: String) -> String { "a=\(address)&p=\(Self.port)&u=\(name)&k=\(password)&f=\(print256)" }

    private func out(_ d: Data, _ to: sockaddr_in) {
        var a = to
        d.withUnsafeBytes { b in
            _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, b.baseAddress, b.count, 0, $0, 16) } }
        }
    }

    private func signed(_ d: Data) -> Bool {  // MESSAGE-INTEGRITY made with our password
        var i = 20
        while i + 4 <= d.count {
            let t = d.u16(i)
            let n = d.u16(i + 2)
            if t == 8, n == 20, i + 24 <= d.count {
                var h = d.prefix(i)
                h[h.startIndex + 2] = UInt8((i + 4) >> 8)
                h[h.startIndex + 3] = UInt8((i + 4) & 255)
                return HMAC<Insecure.SHA1>.isValidAuthenticationCode(
                    d.subdata(in: d.startIndex + i + 4..<d.startIndex + i + 24), authenticating: h, using: SymmetricKey(data: Data(password.utf8)))
            }
            i += 4 + (n + 3) / 4 * 4
        }
        return false
    }

    private func check(_ d: Data, _ from: sockaddr_in) {
        var body = Data()
        body.put16(0x20)
        body.put16(8)
        body.put16(1)
        body.put16(Int(UInt16(bigEndian: from.sin_port) ^ 0x2112))
        body.put32(UInt32(bigEndian: from.sin_addr.s_addr) ^ 0x2112_A442)
        func head(_ n: Int) -> Data {
            var h = Data()
            h.put16(0x0101)
            h.put16(n)
            return h + d.subdata(in: 4..<20)
        }
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: head(body.count + 24) + body, using: SymmetricKey(data: Data(password.utf8)))
        body.put16(8)
        body.put16(20)
        body += Data(mac)
        let f = crc(head(body.count + 8) + body, 0xEDB8_8320) ^ 0x5354_554E
        body.put16(0x8028)
        body.put16(4)
        body.put32(f)
        out(head(body.count) + body, from)
    }

    private func read() {
        var buf = [UInt8](repeating: 0, count: 2048)
        var from = sockaddr_in()
        var len = socklen_t(16)
        let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &buf, 2048, 0, $0, &len) } }
        guard n > 0 else { return }
        let d = Data(buf[0..<n])
        let key = "\(from.sin_addr.s_addr):\(from.sin_port)"
        if d[0] < 4 {
            if n >= 20, d.u16(0) == 1, signed(d) {
                known[key] = Date()
                check(d, from)
            }
            return
        }
        guard known[key] != nil else { return }
        known[key] = Date()
        if inside[key] == nil {
            let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.inner)!, using: .udp)
            inside[key] = c
            c.start(queue: .main)
            func back() {
                c.receiveMessage { [weak self] r, _, _, e in
                    if let r { self?.out(r, from) }
                    if e == nil { back() }
                }
            }
            back()
        }
        inside[key]!.send(content: d, completion: .idempotent)
    }
}

/// Hands out the page itself in the home network, so nothing of it needs the internet. It holds no key: that is only in the QR code.
final class PhonePageServer {
    static let port: UInt16 = 47816
    var failed: (Error) -> Void = { _ in }
    private var l: NWListener?
    private var open: [ObjectIdentifier: NWConnection] = [:]

    init(page: Data, icon: Data) throws {
        let p = NWParameters.tcp
        p.allowLocalEndpointReuse = true
        l = try NWListener(using: p, on: NWEndpoint.Port(rawValue: Self.port)!)
        l?.newConnectionHandler = { [weak self] c in
            // One that asks for nothing doesn't stay, and there are never many.
            guard let self, open.count < 24 else { return c.cancel() }
            let id = ObjectIdentifier(c)
            open[id] = c
            c.stateUpdateHandler = { [weak self] in
                switch $0 {
                case .failed: self?.open[id]?.cancel()
                case .cancelled: self?.open[id] = nil
                default: break
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak c] in c?.cancel() }
            c.start(queue: .main)
            c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { d, _, _, _ in
                let ask = String(decoding: d ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let isIcon = ask == "/icon.png"
                // A page opened by the Apple TV's name asks for the address of today.
                var here: Data?
                if ask == "/where", case .hostPort(.ipv4(let own), _) = c.currentPath?.localEndpoint { here = Data("\(own)".prefix { $0 != "%" }.utf8) }
                let ok = isIcon || here != nil || ask == "/" || ask.hasPrefix("/?")
                let body = isIcon ? icon : here ?? (ok ? page : Data())
                let head =
                    "HTTP/1.1 \(ok ? "200 OK" : "404 Not Found")\r\nContent-Type: \(isIcon ? "image/png" : "text/html; charset=utf-8")\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
                c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
            }
        }
        l?.stateUpdateHandler = { [weak self] in if case .failed(let e) = $0 { self?.failed(e) } }
        l?.start(queue: .main)
    }

    func stop() {
        l?.cancel()
        l = nil
        for c in open.values { c.cancel() }
        open = [:]
    }
}
