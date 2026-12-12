#if os(macOS)
import CryptoKit
import Foundation
import Security

/// Verifies a CRX3 before handing only its signed ZIP payload to the ZIP reader.
enum WebExtensionCRX {
    private typealias Failure = WebExtensionPackage.ValidationError
    static let magic = Data([0x43, 0x72, 0x32, 0x34, 3, 0, 0, 0])
    private static let maximumHeaderBytes = 1024 * 1024
    // Chromium's production Web Store publisher SPKI SHA-256. Test publisher keys are excluded.
    private static let storePublisher = Data([
        0x61, 0xf7, 0xf2, 0xa6, 0xbf, 0xcf, 0x74, 0xcd, 0x0b, 0xc1, 0xfe, 0x24, 0x97, 0xcc, 0x9b, 0x04,
        0x25, 0x4c, 0x65, 0x8f, 0x79, 0xf2, 0x14, 0x53, 0x92, 0x86, 0x7e, 0xa8, 0x36, 0x63, 0x67, 0xcf
    ])

    static func verify(_ bytes: Data, storeItem: ChromeWebStore.Item? = nil) throws -> (archive: Data, signer: Data) {
        guard bytes.count >= 12, bytes.prefix(8) == magic else { throw Failure.invalidCRX }
        let length = bytes.dropFirst(8).prefix(4).enumerated().reduce(0) { result, byte in
            result | Int(byte.element) << (byte.offset * 8)
        }
        guard length <= maximumHeaderBytes, length < bytes.count - 12 else { throw Failure.invalidCRX }
        let start = bytes.startIndex + 12
        let end = start + length
        let header = try fields(bytes[start..<end])
        let signed = try field(10000, in: header)
        let identifier = try field(1, in: fields(signed))
        let archive = bytes[end...]
        guard identifier.count == 16, archive.starts(with: [0x50, 0x4B, 0x03, 0x04]) else { throw Failure.invalidCRX }
        if let storeItem, identifier != storeItem.signedID { throw Failure.storeIdentityMismatch }

        var digest = SHA256()
        digest.update(data: Data("CRX3 SignedData\0".utf8))
        var signedLength = UInt32(signed.count).littleEndian
        withUnsafeBytes(of: &signedLength) { digest.update(bufferPointer: $0) }
        digest.update(data: signed)
        digest.update(data: archive)
        let hash = digest.finalize()

        var signer: Data?
        var hasPublisherProof = false
        for proof in header where proof.number == 2 || proof.number == 3 {
            let parts = try fields(proof.value)
            let key = try field(1, in: parts)
            let signature = try field(2, in: parts)
            guard key.count <= 2048, signature.count <= 1024,
                  valid(signature, for: hash, with: key, rsa: proof.number == 2,
                        minimumRSA: storeItem == nil ? 2048 : 1024) else {
                throw Failure.invalidCRX
            }
            let keyHash = Data(SHA256.hash(data: key))
            if keyHash == storePublisher { hasPublisherProof = true }
            if keyHash.prefix(16) == identifier {
                guard signer == nil || signer == keyHash else { throw Failure.invalidCRX }
                signer = keyHash
            }
        }
        guard let signer else { throw Failure.invalidCRX }
        if storeItem != nil, !hasPublisherProof { throw Failure.storeProofMissing }
        return (Data(archive), signer)
    }

    private static func valid(_ signature: Data, for digest: SHA256.Digest, with publicKey: Data, rsa: Bool,
                              minimumRSA: Int) -> Bool {
        if !rsa {
            guard let key = try? P256.Signing.PublicKey(derRepresentation: publicKey),
                  let proof = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
            return key.isValidSignature(proof, for: digest)
        }
        // Security accepts the RSA key's PKCS#1 bytes, inside the X.509 SubjectPublicKeyInfo.
        var input = publicKey
        guard var spki = derElement(0x30, from: &input), input.isEmpty,
              derElement(0x30, from: &spki)?.elementsEqual([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7,
                                                           0x0D, 0x01, 0x01, 0x01, 0x05, 0x00]) == true,
              let bits = derElement(0x03, from: &spki), spki.isEmpty, bits.first == 0 else { return false }
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic
        ]
        guard let key = SecKeyCreateWithData(Data(bits.dropFirst()) as CFData, attributes as CFDictionary, nil),
              let bits = (SecKeyCopyAttributes(key) as? [String: Any])?[kSecAttrKeySizeInBits as String] as? Int,
              (minimumRSA...8192).contains(bits) else { return false }
        return SecKeyVerifySignature(key, .rsaSignatureDigestPKCS1v15SHA256, Data(digest) as CFData,
                                     signature as CFData, nil)
    }

    private static func derElement(_ tag: UInt8, from input: inout Data) -> Data? {
        guard input.count >= 2, input.removeFirst() == tag else { return nil }
        let first = Int(input.removeFirst())
        var length = first
        if first >= 128 {
            let count = first & 127
            guard (1...2).contains(count), input.count >= count, input.first != 0 else { return nil }
            length = 0
            for _ in 0..<count { length = (length << 8) | Int(input.removeFirst()) }
            guard length >= 128 else { return nil }
        }
        guard length <= input.count else { return nil }
        let element = input.prefix(length)
        input = input.dropFirst(length)
        return element
    }

    private typealias Field = (number: Int, value: Data)

    private static func fields(_ bytes: Data) throws -> [Field] {
        var offset = bytes.startIndex
        func varint() throws -> Int {
            var value = 0
            for shift in stride(from: 0, to: 35, by: 7) {
                guard offset < bytes.endIndex else { throw Failure.invalidCRX }
                let octet = Int(bytes[offset])
                offset += 1
                value |= (octet & 127) << shift
                if octet < 128, value <= UInt32.max { return value }
            }
            throw Failure.invalidCRX
        }
        var result = [Field]()
        while offset < bytes.endIndex {
            let tag = try varint()
            let size = try varint()
            guard result.count < 64, tag >= 8, tag & 7 == 2, size <= bytes.endIndex - offset else {
                throw Failure.invalidCRX
            }
            result.append((tag >> 3, bytes[offset..<offset + size]))
            offset += size
        }
        return result
    }

    private static func field(_ number: Int, in fields: [Field]) throws -> Data {
        let matches = fields.filter { $0.number == number }
        guard matches.count == 1, let value = matches.first?.value, !value.isEmpty else { throw Failure.invalidCRX }
        return value
    }
}
#endif
