import CryptoKit
import Foundation
import Security
import UIKit

/// Notifications on a phone that keeps the remote's page on its Home Screen. The phone gives the
/// Apple TV an address at Apple's push server; Nuvio seals each message for that phone alone and
/// sends it there itself. No server of Nuvio's own is needed, and Apple can't read what it says.
@MainActor
final class PhoneNotices: ObservableObject {
    static let shared = PhoneNotices()

    enum Kind { case downloads, episodes }

    /// A phone that wants them, and which.
    struct Phone: Codable, Equatable {
        let id: String
        let endpoint: URL
        /// The phone's public key and its secret, as its browser gave them.
        let key: String, secret: String
        var downloads: Bool, episodes: Bool
        /// Off: the message doesn't say which title it is about.
        var names: Bool
        /// A tap on a download's message opens the list of downloads. Not in what older versions kept.
        var list: Bool?
        /// What comes after # in the page's address, to open the remote with a tap on the message.
        var home = ""

        func wants(_ kind: Kind) -> Bool { kind == .downloads ? downloads : episodes }
    }

    nonisolated static let page = "https://david325345.github.io/nuvio-openings/remote/"
    private static let storeKey = "nuvio.tv.phoneRemote.notices", most = 6
    private let store: UserDefaults
    @Published private(set) var phones: [Phone] {
        didSet {
            guard phones != oldValue else { return }
            store.set(try? JSONEncoder().encode(phones), forKey: Self.storeKey)
            let wanted = oldValue.contains { $0.episodes }, wants = phones.contains { $0.episodes }
            if wants != wanted { NewEpisodeWatch.turned(on: wants, store: store) }
        }
    }
    private var sending: [UUID: Task<Void, Never>] = [:]

    init(store: UserDefaults = .standard) {
        self.store = store
        phones = store.data(forKey: Self.storeKey).flatMap { try? JSONDecoder().decode([Phone].self, from: $0) } ?? []
    }

    func wants(_ kind: Kind) -> Bool { PhoneRemote.shared.isOn && phones.contains { $0.wants(kind) } }

    // MARK: From the phone

    /// What the page needs to know: Nuvio's key, without which it can't ask for an address, and what is on.
    func state(of phone: String) -> [String: Any] {
        guard let key = try? Self.signingKey() else { return [:] }
        var state: [String: Any] = ["key": WebPush.text(key.publicKey.x963Representation)]
        if let phone = phones.first(where: { $0.id == phone }) {
            state["on"] = ["downloads": phone.downloads, "episodes": phone.episodes, "names": phone.names, "list": phone.list == true]
        }
        return state
    }

    /// Takes over what the page says; true when this phone has just been added.
    @discardableResult
    func keep(_ said: [String: Any], of id: String, home: String) -> Bool {
        let known = phones.contains { $0.id == id }
        guard let phone = Self.phone(said, id: id, home: home) else {
            phones.removeAll { $0.id == id }
            return false
        }
        // Its place stays: the oldest goes when there are too many.
        if let index = phones.firstIndex(where: { $0.id == id }) { phones[index] = phone } else { phones = Array((phones + [phone]).suffix(Self.most)) }
        return !known
    }

    /// Nil when nothing is wanted or the address isn't one at Apple's push server.
    nonisolated static func phone(_ said: [String: Any], id: String, home: String) -> Phone? {
        guard (6...16).contains(id.count), id.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber) }),
              let endpoint = (said["endpoint"] as? String).flatMap(URL.init(string:)), endpoint.scheme == "https",
              endpoint.host()?.hasSuffix(".push.apple.com") == true, endpoint.absoluteString.count < 1000,
              let key = said["p256dh"] as? String, WebPush.data(key)?.count == 65,
              let secret = said["auth"] as? String, WebPush.data(secret)?.count == 16 else { return nil }
        let phone = Phone(
            id: id, endpoint: endpoint, key: key, secret: secret,
            downloads: said["downloads"] as? Bool == true, episodes: said["episodes"] as? Bool == true,
            names: said["names"] as? Bool != false, list: said["list"] as? Bool, home: home
        )
        return phone.downloads || phone.episodes ? phone : nil
    }

    /// Every phone has to be added again.
    func forget() { phones = [] }

    // MARK: To the phone

    /// `name` is the title it is about, `text` what happened to it, without the title.
    func tell(_ kind: Kind, name: String, _ text: String) {
        guard PhoneRemote.shared.isOn else { return }
        for phone in phones where phone.wants(kind) { send(phone.names ? name : "Nuvio", text, to: phone, opening: kind == .downloads && phone.list == true ? "get" : nil) }
    }

    /// The first message to a phone, so that its owner sees that it works.
    func greet(_ id: String) {
        guard let phone = phones.first(where: { $0.id == id }) else { return }
        send("Nuvio", L10n.string("phone_notice_on", fallback: "Notifications from the Apple TV are on."), to: phone)
    }

    /// tvOS puts Nuvio to sleep again as soon as it says that it is done.
    func settle() async {
        for task in sending.values { await task.value }
    }

    private func send(_ title: String, _ text: String, to phone: Phone, opening page: String? = nil) {
        let fragment = PhoneRemote.shared.fragment ?? phone.home
        let message: [String: Any] = [
            // The number tells the phone that this is the message itself: it shows it without running anything.
            "web_push": 8030,
            "notification": [
                "title": String(title.prefix(120)), "body": String(text.prefix(240)),
                "navigate": Self.page + (fragment.isEmpty ? "" : "#\(fragment)&i=\(phone.id)" + (page.map { "&go=\($0)" } ?? "")),
            ],
        ]
        guard let key = try? Self.signingKey(), let data = try? JSONSerialization.data(withJSONObject: message),
              let request = try? WebPush.request(data, to: phone.endpoint, key: phone.key, secret: phone.secret, signedBy: key) else { return }
        let id = UUID()
        let time = UIApplication.shared.beginBackgroundTask(withName: "Phone notice")
        sending[id] = Task {
            await deliver(request, to: phone)
            sending[id] = nil
            UIApplication.shared.endBackgroundTask(time)
        }
    }

    private func deliver(_ request: URLRequest, to phone: Phone) async {
        for wait in [0.0, 3, 8] {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode
            phoneLog.notice("notice: \(status ?? 0)")
            switch status {
            // The page was taken off the Home Screen, or its notifications were turned off there.
            case 404, 410: return phones.removeAll { $0.endpoint == phone.endpoint }
            case nil, 429, .some(500...): continue
            default: return
            }
        }
    }

    // MARK: Nuvio's key

    private static var signing: P256.Signing.PrivateKey?

    /// Made once and kept: a phone takes messages only from the key it was given.
    private static func signingKey() throws -> P256.Signing.PrivateKey {
        if let signing { return signing }
        let place: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.nuvio.tv.phone-notices", kSecAttrAccount: "key"]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(place.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        if status == errSecSuccess, let data = found as? Data, let key = try? P256.Signing.PrivateKey(rawRepresentation: data) {
            signing = key
            return key
        }
        // Not when it is only out of reach just now: a new one would cut off every phone.
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PhoneIdentity.Failure.keychain(status) }
        let key = P256.Signing.PrivateKey()
        SecItemDelete(place as CFDictionary)
        let added = SecItemAdd(place.merging([
            kSecValueData: key.rawRepresentation, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { throw PhoneIdentity.Failure.keychain(added) }
        signing = key
        return key
    }
}

/// A message for a web page's push address (RFC 8030), sealed for its phone (RFC 8291) and signed by Nuvio (RFC 8292).
enum WebPush {
    static func text(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func data(_ text: String) -> Data? {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }

    static func sealed(
        _ message: Data, key phone: Data, secret: Data,
        own: P256.KeyAgreement.PrivateKey = .init(), salt: Data = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    ) throws -> Data {
        let mine = own.publicKey.x963Representation
        let shared = try own.sharedSecretFromKeyAgreement(with: .init(x963Representation: phone)).withUnsafeBytes { SymmetricKey(data: $0) }
        func derived(_ from: SymmetricKey, _ salt: Data, _ info: Data, _ count: Int) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: from, salt: salt, info: info, outputByteCount: count)
        }
        let input = derived(shared, secret, Data("WebPush: info\0".utf8) + phone + mine, 32)
        let key = derived(input, salt, Data("Content-Encoding: aes128gcm\0".utf8), 16)
        let nonce = derived(input, salt, Data("Content-Encoding: nonce\0".utf8), 12).withUnsafeBytes { Data($0) }
        let box = try AES.GCM.seal(message + [2], using: key, nonce: .init(data: nonce))
        // One record of at most 4096 bytes, and the key it was sealed with.
        return salt + Data([0, 0, 16, 0, UInt8(mine.count)]) + mine + box.ciphertext + box.tag
    }

    static func request(
        _ message: Data, to endpoint: URL, key: String, secret: String, signedBy own: P256.Signing.PrivateKey, now: Date = .now
    ) throws -> URLRequest {
        guard let host = endpoint.host(), let key = data(key), let secret = data(secret) else { throw URLError(.badURL) }
        let claims: [String: Any] = ["aud": "https://\(host)", "exp": Int(now.timeIntervalSince1970) + 12 * 3600, "sub": PhoneNotices.page]
        let signed = text(Data(#"{"typ":"JWT","alg":"ES256"}"#.utf8)) + "." + text(try JSONSerialization.data(withJSONObject: claims, options: .sortedKeys))
        let signature = try own.signature(for: Data(signed.utf8)).rawRepresentation
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = try sealed(message, key: key, secret: secret)
        request.setValue("vapid t=\(signed).\(text(signature)), k=\(text(own.publicKey.x963Representation))", forHTTPHeaderField: "Authorization")
        request.setValue("aes128gcm", forHTTPHeaderField: "Content-Encoding")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        // A phone that is off gets it within a day.
        request.setValue("86400", forHTTPHeaderField: "TTL")
        return request
    }
}
