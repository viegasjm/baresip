import Foundation

@main struct AccountTransferTests {
    static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw AppError.message(message) }
    }
    static func rejects(_ operation: () throws -> Void) throws {
        do { try operation() }
        catch { return }
        throw AppError.message("Expected the invalid operation to be rejected")
    }

    @MainActor static func main() throws {
        var first = SIPAccount(label: "Work", username: "alice", domain: "sip.example.test", authUser: "auth-alice", proxy: "proxy.example.test:5061", phoneNumbers: "+12025550123", transport: "TCP")
        first.codecs.reverse()
        first.codecs[1].enabled = false
        first.headers = [SIPHeader(name: "X-Test", value: "portable value")]
        let second = SIPAccount(label: "Personal", username: "bob", domain: "voice.example.test", register: false)
        let archive = AccountArchive(entries: [
            .init(account: first, password: "synthetic; password\nwith UTF8 é"),
            .init(account: second, password: "")
        ])
        let exportPassword = "travel\0 passphrase 🧳"
        let encrypted = try archive.encrypted(password: exportPassword)
        let decoded = try AccountArchive.decrypt(encrypted, password: exportPassword)
        try require(decoded.entries.map(\.account) == archive.entries.map(\.account), "Account settings changed during round-trip")
        try require(decoded.entries.map(\.password) == archive.entries.map(\.password), "SIP passwords changed during round-trip")
        let text = String(decoding: encrypted, as: UTF8.self)
        try require(!text.contains(first.domain) && !text.contains("synthetic; password"), "Plaintext account data appeared in export")
        try require(try archive.encrypted(password: exportPassword) != encrypted, "Export encryption reused randomness")
        try rejects { _ = try AccountArchive.decrypt(encrypted, password: "incorrect password") }
        try rejects { _ = try archive.encrypted(password: "short") }
        try rejects { _ = try AccountArchive.decrypt(Data("[]".utf8), password: exportPassword) }
        try rejects { _ = try AccountArchive.decrypt(Data(count: AccountArchive.maximumFileSize + 1), password: exportPassword) }
        var envelope = try JSONSerialization.jsonObject(with: encrypted) as! [String: Any]
        var sealed = Data(base64Encoded: envelope["sealed"] as! String)!
        sealed[sealed.count - 1] ^= 1
        envelope["sealed"] = sealed.base64EncodedString()
        let tampered = try JSONSerialization.data(withJSONObject: envelope)
        try rejects { _ = try AccountArchive.decrypt(tampered, password: exportPassword) }
        envelope["version"] = 2
        let unsupported = try JSONSerialization.data(withJSONObject: envelope)
        try rejects { _ = try AccountArchive.decrypt(unsupported, password: exportPassword) }
        try rejects { try AccountArchive(entries: []).validate() }
        try rejects { try AccountArchive(entries: [archive.entries[0], archive.entries[0]]).validate() }
        print("PASS encrypted archive round-trip, Unicode passwords, randomized encryption, wrong password, tampering, malformed and oversized files")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("account-transfer-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = Store(storageURL: folder.appendingPathComponent("source/accounts.json"), audioCatalog: { AudioDeviceCatalog() })
        try source.save(first, password: archive.entries[0].password)
        try source.save(second, password: "")
        let exported = try source.accountArchive(for: source.accounts)
        try require(exported.entries.map(\.password) == archive.entries.map(\.password), "Export did not load saved credentials")

        let target = Store(storageURL: folder.appendingPathComponent("target/accounts.json"), audioCatalog: { AudioDeviceCatalog() })
        var existing = first
        existing.id = UUID()
        existing.label = "Keep this name"
        try target.save(existing, password: "keep-existing-password")
        try require(try target.importAccounts(decoded) == 1, "Import did not skip duplicate SIP account")
        try require(target.accounts.first == existing, "Existing account was overwritten")
        let keptPassword = try Passwords.load(existing.id, directory: target.credentialDirectory)
        try require(keptPassword == "keep-existing-password", "Existing credential was overwritten")
        let imported = target.accounts.last!
        try require(imported.id != second.id && imported.aor == second.aor && !imported.register, "Imported account settings or ID are incorrect")
        try require(try target.importAccounts(decoded) == 0 && target.accounts.count == 2, "Repeated import duplicated accounts")
        try require(!target.connected && target.activeAccounts.isEmpty, "Import activated SIP accounts")
        let restored = Store(storageURL: folder.appendingPathComponent("target/accounts.json"), audioCatalog: { AudioDeviceCatalog() })
        try require(restored.accounts == target.accounts, "Imported accounts were not persisted")

        let fresh = Store(storageURL: folder.appendingPathComponent("fresh/accounts.json"), audioCatalog: { AudioDeviceCatalog() })
        try require(try fresh.importAccounts(decoded) == 2, "Fresh Mac import did not add both accounts")
        let freshAccount = fresh.accounts[0]
        try require(freshAccount.codecs == first.codecs && freshAccount.headers.map(\.value) == first.headers.map(\.value) && freshAccount.proxy == first.proxy && freshAccount.authUser == first.authUser && freshAccount.phoneNumbers == first.phoneNumbers, "Connection, codec or header settings were lost")
        try require(try Passwords.load(freshAccount.id, directory: fresh.credentialDirectory) == archive.entries[0].password, "Imported SIP password did not persist")
        let mode = try FileManager.default.attributesOfItem(atPath: fresh.credentialDirectory!.appendingPathComponent(freshAccount.id.uuidString).path)[.posixPermissions] as! NSNumber
        try require(mode.intValue == 0o600, "Imported credential permissions are incorrect")
        print("PASS fresh-Mac import, saved credentials, all settings, duplicate preservation, repeat import, offline state and reload")

        let failingURL = folder.appendingPathComponent("failing/accounts.json")
        try FileManager.default.createDirectory(at: failingURL, withIntermediateDirectories: true)
        let failing = Store(storageURL: failingURL, audioCatalog: { AudioDeviceCatalog() })
        try rejects { _ = try failing.importAccounts(decoded) }
        try require(failing.accounts.isEmpty, "Failed import changed accounts in memory")
        let files = try FileManager.default.contentsOfDirectory(atPath: failing.credentialDirectory!.path)
        try require(files.isEmpty, "Failed import left partial credentials")
        fresh.calls = [SIPCall(id: "busy-call", account: first.aor, peer: second.aor, state: "Connected", incoming: false)]
        try rejects { _ = try fresh.importAccounts(decoded) }
        print("PASS import rollback after storage failure and active-call protection")
    }
}
