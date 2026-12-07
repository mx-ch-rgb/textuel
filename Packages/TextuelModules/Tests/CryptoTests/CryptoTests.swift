import XCTest
import CryptoKit
@testable import Crypto
import TextuelKit

final class CryptoTests: XCTestCase {
    func testFingerprintFormat() {
        let f = Fingerprint.formatted(Data("abc".utf8))
        XCTAssertEqual(f.replacingOccurrences(of: " ", with: ""), "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD")
        XCTAssertEqual(f.split(separator: " ").count, 16)
        XCTAssertEqual(Fingerprint.short(f), "BA78 … 15AD")
    }

    func testVaultRoundTripAndTamperDetection() throws {
        let v = SymmetricVault(key: SymmetricKey(size: .bits256))
        var sealed = try v.sealString("Rapport confidentiel")
        XCTAssertFalse(String(decoding: sealed, as: UTF8.self).contains("Rapport"))
        XCTAssertEqual(try v.openString(sealed), "Rapport confidentiel")
        sealed[sealed.count - 1] ^= 0xFF
        XCTAssertThrowsError(try v.open(sealed))
    }

    func testVaultKeyIsPersistedOnce() throws {
        final class Mem: SecretStore, @unchecked Sendable {
            var d: [String: Data] = [:]
            func set(_ s: Data, for k: String) throws { d[k] = s }
            func get(_ k: String) throws -> Data? { d[k] }
            func remove(_ k: String) throws { d[k] = nil }
        }
        let m = Mem()
        let a = try SymmetricVault.loadOrCreate(secretKey: "k", in: m)
        let b = try SymmetricVault.loadOrCreate(secretKey: "k", in: m)
        XCTAssertEqual(try b.openString(a.sealString("x")), "x")
    }

    func testWipe() {
        var d = Data("secret".utf8)
        SecureMemory.wipe(&d)
        XCTAssertTrue(d.isEmpty)
    }

    func testPGPDetectionNeverClaimsVerification() {
        XCTAssertEqual(PGPDetector.detect(rootContentType: "multipart/signed", protocolParameter: "application/pgp-signature", body: ""), .signedNotVerified)
        XCTAssertEqual(PGPDetector.detect(rootContentType: "text/plain", protocolParameter: nil, body: "-----BEGIN PGP MESSAGE-----"), .encryptedNotDecrypted)
        XCTAssertEqual(PGPDetector.detect(rootContentType: "text/plain", protocolParameter: nil, body: "bonjour"), .none)
        XCTAssertFalse(PGPStatus.signedNotVerified.libelle!.lowercased().contains("vérifié —"))
        XCTAssertTrue(PGPStatus.signedNotVerified.libelle!.contains("non vérifié"))
    }

    func testPGPEngineIsUnavailable() async {
        do {
            _ = try await UnavailablePGPEngine().sign("x", keyFingerprint: "y")
            XCTFail("PGP ne doit pas être disponible")
        } catch {
            XCTAssertTrue((error as? LocalizedError)?.errorDescription?.contains("PGP") ?? false)
        }
    }

    func testPKCEChallenge() {
        // RFC 7636 annexe B
        XCTAssertEqual(RandomBytes.sha256Base64URL("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(RandomBytes.make(32).count, 32)
    }
}
