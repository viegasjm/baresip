import Foundation
import CryptoKit
import CommonCrypto
import Security

/// Portable encrypted accounts, independent of the local account IDs.
struct AccountArchive: Codable {
    struct Entry: Codable {
        var account: SIPAccount
        let password: String
    }

    let entries: [Entry]
    static let maximumFileSize = 2 * 1024 * 1024
    private static let rounds: UInt32 = 600_000
    private static let context = Data("BaresipMac account archive version 1".utf8)

    private struct Envelope: Codable {
        let format: String
        let version: Int
        let salt: Data
        let sealed: Data
    }

    func validate() throws {
        guard !entries.isEmpty, entries.count <= 100 else {
            throw AppError.message("An account export must contain between 1 and 100 accounts.")
        }
        var addresses = Set<String>()
        for entry in entries {
            try entry.account.validate()
            _ = try Passwords.commandValue(entry.password)
            guard addresses.insert(SIPCall.uriIdentity(entry.account.aor)).inserted else {
                throw AppError.message("The file contains duplicate SIP accounts.")
            }
        }
    }

    func encrypted(password: String) throws -> Data {
        try validate()
        guard password.count >= 10 else {
            throw AppError.message("Use at least 10 characters for the export password.")
        }
        var salt = Data(count: 16)
        let randomStatus = salt.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard randomStatus == errSecSuccess else {
            throw AppError.message("Could not generate encryption data. Try exporting again.")
        }
        let key = try Self.key(password: password, salt: salt)
        let plaintext = try JSONEncoder().encode(self)
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: Self.context)
        guard let sealed = box.combined else {
            throw AppError.message("Could not encrypt the accounts.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Envelope(format: "BaresipMac Accounts", version: 1, salt: salt, sealed: sealed))
        guard data.count <= Self.maximumFileSize else {
            throw AppError.message("The accounts exceed the 2 MB export limit.")
        }
        return data
    }

    static func decrypt(_ data: Data, password: String) throws -> AccountArchive {
        guard !data.isEmpty, data.count <= maximumFileSize else {
            throw AppError.message("Choose an account export file smaller than 2 MB.")
        }
        let envelope: Envelope
        do { envelope = try JSONDecoder().decode(Envelope.self, from: data) }
        catch { throw AppError.message("This is not a Baresip Mac account export.") }
        guard envelope.format == "BaresipMac Accounts", envelope.version == 1,
              envelope.salt.count == 16, envelope.sealed.count >= 28 else {
            throw AppError.message("This account export format is unsupported or damaged.")
        }
        let plaintext: Data
        do {
            let key = try key(password: password, salt: envelope.salt)
            let box = try AES.GCM.SealedBox(combined: envelope.sealed)
            plaintext = try AES.GCM.open(box, using: key, authenticating: context)
        } catch {
            throw AppError.message("The export password is incorrect or the file is damaged.")
        }
        let archive: AccountArchive
        do { archive = try JSONDecoder().decode(AccountArchive.self, from: plaintext) }
        catch { throw AppError.message("The account data in this export is invalid.") }
        try archive.validate()
        return archive
    }

    private static func key(password: String, salt: Data) throws -> SymmetricKey {
        let passwordData = Data(password.utf8)
        guard !passwordData.isEmpty, passwordData.count <= 4096 else {
            throw AppError.message("Enter an export password of at most 4,096 bytes.")
        }
        var derived = Data(count: 32)
        let status = passwordData.withUnsafeBytes { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                derived.withUnsafeMutableBytes { output in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.bindMemory(to: Int8.self).baseAddress, passwordData.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
                        output.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        guard status == kCCSuccess else { throw AppError.message("Could not unlock the export file.") }
        return SymmetricKey(data: derived)
    }
}
