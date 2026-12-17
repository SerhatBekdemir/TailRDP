import Foundation
import LocalAuthentication
import Security

/// Per-host RDP passwords stored locally in Application Support (not macOS Keychain).
/// Avoids the system "login keychain password" dialog on every ad-hoc app rebuild.
final class CredentialStore {
    static let shared = CredentialStore()
    static let service = "app.tailrdp"

    private let fileURL: URL
    private let lock = NSLock()
    private var passwords: [String: String] = [:]

    private init(fileURL: URL, migrateKeychain: Bool) {
        self.fileURL = fileURL
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        loadFromDisk()
        if migrateKeychain { migrateFromKeychainIfNeeded() }
    }

    private convenience init() {
        // Never run Keychain migration against a QA data-dir override.
        self.init(
            fileURL: AppDataDir.base.appendingPathComponent("credentials.json"),
            migrateKeychain: AppDataDir.override == nil
        )
    }

    /// Isolated store for unit tests — does not touch Application Support or Keychain.
    convenience init(testFileURL: URL) {
        self.init(fileURL: testFileURL, migrateKeychain: false)
    }

    func password(for id: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return passwords[id]
    }

    func hasPassword(for id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let pwd = passwords[id] else { return false }
        return !pwd.isEmpty
    }

    @discardableResult
    func set(_ password: String, for id: String) -> Bool {
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        defer { lock.unlock() }
        if trimmed.isEmpty {
            passwords.removeValue(forKey: id)
        } else {
            passwords[id] = trimmed
        }
        return saveToDisk()
    }

    func remove(for id: String) {
        lock.lock()
        defer { lock.unlock() }
        passwords.removeValue(forKey: id)
        _ = saveToDisk()
    }

    // MARK: - Private

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        guard let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            // The next set() would overwrite every saved password; keep the unreadable file.
            AppDataDir.moveAside(fileURL)
            return
        }
        passwords = dict
    }

    @discardableResult
    private func saveToDisk() -> Bool {
        do {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            let data = try enc.encode(passwords)
            try data.write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o600))],
                ofItemAtPath: fileURL.path
            )
            return true
        } catch {
            return false
        }
    }

    /// One-time silent import from legacy Keychain items, then delete them so macOS never prompts.
    private func migrateFromKeychainIfNeeded() {
        let flag = "app.tailrdp.keychainMigratedToFile"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }

        let context = LAContext()
        context.interactionNotAllowed = true

        // macOS rejects kSecReturnData with kSecMatchLimitAll (errSecParam): list accounts first,
        // then read each password on its own.
        let listQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecUseAuthenticationContext as String: context,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(listQuery as CFDictionary, &result)
        if status == errSecItemNotFound {
            UserDefaults.standard.set(true, forKey: flag)
            return
        }
        guard status == errSecSuccess else { return }  // retry next launch; delete nothing

        let accounts = ((result as? [[String: Any]]) ?? [])
            .compactMap { $0[kSecAttrAccount as String] as? String }
        var imported: [String] = []
        for account in accounts {
            var data: CFTypeRef?
            let itemQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: Self.service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
                kSecUseAuthenticationContext as String: context,
            ]
            guard SecItemCopyMatching(itemQuery as CFDictionary, &data) == errSecSuccess,
                  let bytes = data as? Data,
                  let pwd = String(data: bytes, encoding: .utf8), !pwd.isEmpty else { continue }
            if passwords[account] == nil { passwords[account] = pwd }
            imported.append(account)
        }
        guard imported.isEmpty || saveToDisk() else { return }

        // Delete only what is now safe on disk; unreadable items stay for the next launch.
        for account in imported {
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: Self.service,
                kSecAttrAccount as String: account,
            ] as CFDictionary)
        }
        if imported.count == accounts.count { UserDefaults.standard.set(true, forKey: flag) }
    }
}
