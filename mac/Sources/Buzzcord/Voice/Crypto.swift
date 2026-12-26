import CryptoKit
import Foundation

// Crypto building blocks for voice (transport encryption and DAVE), on top of CryptoKit.

// What the voice crypto and MLS code throws. The cases mirror the Windows version's exceptions:
// bytes that don't parse, a message that parses but is wrong, and features DAVE never uses.
enum MlsError: Error, LocalizedError, CustomStringConvertible {
    case format(String)
    case invalid(String)
    case notSupported(String)

    var description: String {
        switch self {
        case .format(let s), .invalid(let s), .notSupported(let s): return s
        }
    }

    var errorDescription: String? { description }
}

enum Hex {
    static func decode(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(hex.utf8.count / 2)
        var hi: UInt8? = nil
        for c in hex.utf8 {
            let v: UInt8
            switch c {
            case 48...57: v = c - 48
            case 97...102: v = c - 87
            case 65...70: v = c - 55
            default: continue   // spaces
            }
            if let h = hi { out.append(h << 4 | v); hi = nil } else { hi = v }
        }
        return out
    }

    static func encode(_ b: [UInt8]?) -> String {
        guard let b else { return "" }
        let digits = Array("0123456789abcdef".utf8)
        var s = [UInt8]()
        s.reserveCapacity(b.count * 2)
        for x in b { s.append(digits[Int(x >> 4)]); s.append(digits[Int(x & 15)]) }
        return String(decoding: s, as: UTF8.self)
    }
}

enum Bytes {
    static func concat(_ parts: [UInt8]...) -> [UInt8] {
        var r = [UInt8]()
        r.reserveCapacity(parts.reduce(0) { $0 + $1.count })
        for p in parts { r.append(contentsOf: p) }
        return r
    }

    static func slice(_ b: [UInt8], _ offset: Int, _ count: Int) -> [UInt8] {
        Array(b[offset..<offset + count])
    }

    // Compares without stopping at the first difference, so timing says nothing about where.
    static func equal(_ a: [UInt8], _ aOff: Int, _ b: [UInt8], _ bOff: Int, _ count: Int) -> Bool {
        var diff: UInt8 = 0
        for i in 0..<count { diff |= a[aOff + i] ^ b[bOff + i] }
        return diff == 0
    }

    static func equal(_ a: [UInt8]?, _ b: [UInt8]?) -> Bool {
        guard let a, let b, a.count == b.count else { return false }
        return equal(a, 0, b, 0, a.count)
    }

    static func u16(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
}

// AES-GCM (NIST SP 800-38D) with 96-bit nonces and any tag length from 4 to 16 bytes. CryptoKit
// only opens 16-byte tags and DAVE uses 8-byte ones. But encrypting twice with the same nonce
// gives the original back, so a short tag is checked by sealing once more and comparing.
final class AesGcm: Sendable {
    private let key: SymmetricKey

    init(key: [UInt8]) throws {
        guard key.count == 16 || key.count == 32 else { throw MlsError.invalid("AES key must be 16 or 32 bytes") }
        self.key = SymmetricKey(data: key)
    }

    // The ciphertext and its whole tag.
    private func box(_ nonce: [UInt8], _ data: ArraySlice<UInt8>, _ aad: [UInt8]) -> (text: [UInt8], tag: [UInt8]) {
        precondition(nonce.count == 12, "GCM nonce must be 12 bytes")
        // Fails only for a wrong nonce length or 64 GB of data.
        let b = try! AES.GCM.seal(data, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        return ([UInt8](b.ciphertext), [UInt8](b.tag))
    }

    // Returns ciphertext followed by the tag.
    func seal(nonce: [UInt8], plaintext: [UInt8], aad: [UInt8]?, tagLength: Int) -> [UInt8] {
        precondition(tagLength >= 4 && tagLength <= 16, "GCM tag must be 4 to 16 bytes")
        let b = box(nonce, plaintext[...], aad ?? [])
        return b.text + b.tag.prefix(tagLength)
    }

    // Ciphertext followed by the tag in; plaintext out, or nil if it was tampered with.
    func open(nonce: [UInt8], sealed: [UInt8], aad: [UInt8]?, tagLength: Int) -> [UInt8]? {
        open(nonce: nonce, data: sealed, offset: 0, count: sealed.count, aad: aad, tagLength: tagLength)
    }

    func open(nonce: [UInt8], data: [UInt8], offset: Int, count: Int, aad: [UInt8]?, tagLength: Int) -> [UInt8]? {
        precondition(tagLength >= 4 && tagLength <= 16, "GCM tag must be 4 to 16 bytes")
        let n = count - tagLength
        if n < 0 { return nil }
        let plain = box(nonce, data[offset..<(offset + n)], []).text
        let tag = box(nonce, plain[...], aad ?? []).tag
        return Bytes.equal(tag, 0, data, offset + n, tagLength) ? plain : nil
    }
}

// HKDF with SHA-256 (RFC 5869).
enum Hkdf {
    static func extract(salt: [UInt8]?, ikm: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: ikm, using: SymmetricKey(data: salt ?? [])))
    }

    static func expand(prk: [UInt8], info: [UInt8]?, length: Int) -> [UInt8] {
        precondition(length <= 255 * 32, "HKDF output too long")
        let key = SymmetricKey(data: prk)
        var output = [UInt8]()
        output.reserveCapacity(length)
        var t = [UInt8]()
        var i: UInt8 = 1
        while output.count < length {
            var h = HMAC<SHA256>(key: key)
            h.update(data: t)
            if let info { h.update(data: info) }
            h.update(data: [i])
            t = Array(h.finalize())
            output.append(contentsOf: t.prefix(length - output.count))
            i &+= 1
        }
        return output
    }
}
