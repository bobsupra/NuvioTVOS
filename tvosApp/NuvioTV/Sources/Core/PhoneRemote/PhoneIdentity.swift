import Foundation
import Security

/// The key and certificate the Apple TV shows a phone. Both are made here and stay in the keychain;
/// the phone knows the certificate by its fingerprint, which is in the QR code.
enum PhoneIdentity {
    enum Failure: Error { case keychain(OSStatus), noKey, noCertificate, portTaken(Int32) }

    private static let tag = Data("com.nuvio.tv.phone-remote".utf8)
    private static let label = "Nuvio Phone Remote"

    static func load() throws -> SecIdentity {
        if let kept = find() { return kept }
        SecItemDelete([kSecClass: kSecClassKey, kSecAttrApplicationTag: tag] as CFDictionary)
        SecItemDelete([kSecClass: kSecClassCertificate, kSecAttrLabel: label] as CFDictionary)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [
                kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ] as [CFString: Any],
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else { throw Failure.noKey }
        guard let certificate = certificate(for: key) else { throw Failure.noCertificate }
        let status = SecItemAdd([kSecClass: kSecClassCertificate, kSecValueRef: certificate, kSecAttrLabel: label] as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw Failure.keychain(status) }
        guard let made = find() else { throw Failure.noCertificate }
        return made
    }

    private static func find() -> SecIdentity? {
        var found: CFTypeRef?
        let query = [kSecClass: kSecClassIdentity, kSecAttrApplicationTag: tag, kSecReturnRef: true] as CFDictionary
        guard SecItemCopyMatching(query, &found) == errSecSuccess, let found else { return nil }
        return (found as! SecIdentity)
    }

    /// A certificate that `key` signs itself.
    private static func certificate(for key: SecKey) -> SecCertificate? {
        func der(_ tag: UInt8, _ parts: Data...) -> Data {
            let body = parts.reduce(Data(), +), count = body.count
            let length: [UInt8] = count < 128 ? [UInt8(count)] : count < 256 ? [0x81, UInt8(count)] : [0x82, UInt8(count >> 8), UInt8(count & 255)]
            return Data([tag]) + Data(length) + body
        }
        guard let open = SecKeyCopyPublicKey(key), let point = SecKeyCopyExternalRepresentation(open, nil) as Data? else { return nil }
        let ecdsaSHA256 = der(0x30, der(0x06, Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])))
        let name = der(0x30, der(0x31, der(0x30, der(0x06, Data([0x55, 0x04, 0x03])), der(0x0C, Data("Nuvio".utf8)))))
        let serial = Data([0x01] + (0..<8).map { _ in UInt8.random(in: 0...255) })
        let publicKey = der(
            0x30,
            der(0x30, der(0x06, Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01])), der(0x06, Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]))),
            der(0x03, Data([0]) + point)
        )
        let body = der(
            0x30, der(0xA0, der(0x02, Data([2]))), der(0x02, serial), ecdsaSHA256, name,
            der(0x30, der(0x17, Data("250101000000Z".utf8)), der(0x17, Data("491231235959Z".utf8))), name, publicKey
        )
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, body as CFData, nil) as Data? else { return nil }
        return SecCertificateCreateWithData(nil, der(0x30, body, ecdsaSHA256, der(0x03, Data([0]) + signature)) as CFData)
    }
}
