import Foundation
import CommonCrypto
import Security

enum PasswordHasherError: Error, LocalizedError {
    case randomBytesFailed(OSStatus)
    case derivationFailed(Int32)
    case invalidPassword(String)

    var errorDescription: String? {
        switch self {
        case .randomBytesFailed:
            return "无法生成安全随机盐，请重试"
        case .derivationFailed:
            return "无法派生密码校验值，请重试"
        case .invalidPassword(let detail):
            return detail
        }
    }
}

/// 仅保存在 Keychain 中的密码校验记录；不保存明文，不上传云端。
struct StoredPasswordRecord: Codable, Equatable, Sendable {
    var version: Int
    var salt: Data
    var iterations: UInt32
    var derivedKey: Data
    var keyLength: Int
}

/// PBKDF2-HMAC-SHA256（CommonCrypto 的系统实现），随机 32 字节盐，输出 32 字节；
/// 迭代次数记录在 Keychain 记录中，未来提高次数仍可验证旧密码。
enum PasswordHasher {
    static let currentVersion = 1
    static let defaultIterations: UInt32 = 210_000
    static let saltLength = 32
    static let keyLength = 32

    static func makeRecord(password: String, iterations: UInt32 = defaultIterations) throws -> StoredPasswordRecord {
        try validatePassword(password)
        let salt = try randomBytes(count: saltLength)
        let key = try derive(password: password, salt: salt, iterations: iterations, keyLength: keyLength)
        return StoredPasswordRecord(
            version: currentVersion,
            salt: salt,
            iterations: iterations,
            derivedKey: key,
            keyLength: keyLength
        )
    }

    static func verify(password: String, record: StoredPasswordRecord) -> Bool {
        guard record.iterations > 0, record.keyLength >= 16, record.keyLength <= 64,
              record.salt.count >= 16, record.derivedKey.count == record.keyLength,
              !password.contains("\0") else { return false }
        do {
            let candidate = try derive(password: password, salt: record.salt, iterations: record.iterations, keyLength: record.keyLength)
            return constantTimeEqual(candidate, record.derivedKey)
        } catch {
            return false
        }
    }

    static func validatePassword(_ password: String) throws {
        guard password.count >= 6 else {
            throw PasswordHasherError.invalidPassword("应用密码至少需要 6 位")
        }
        guard password.count <= 64 else {
            throw PasswordHasherError.invalidPassword("应用密码不能超过 64 位")
        }
        guard !password.contains("\0") else {
            throw PasswordHasherError.invalidPassword("应用密码包含不支持的字符")
        }
    }

    static func derive(password: String, salt: Data, iterations: UInt32, keyLength: Int) throws -> Data {
        guard !password.isEmpty else { throw PasswordHasherError.invalidPassword("请输入应用密码") }
        var derived = [UInt8](repeating: 0, count: keyLength)
        let status: Int32 = password.withCString { passwordPointer in
            salt.withUnsafeBytes { saltRaw in
                derived.withUnsafeMutableBytes { derivedRaw in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordPointer,
                        password.utf8.count,
                        saltRaw.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        derivedRaw.bindMemory(to: UInt8.self).baseAddress,
                        keyLength
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw PasswordHasherError.derivationFailed(status)
        }
        return Data(derived)
    }

    static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else { throw PasswordHasherError.randomBytesFailed(status) }
        return Data(bytes)
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(lhs, rhs) { difference |= a ^ b }
        return difference == 0
    }
}

/// 最小化 Keychain 封装：通用密码项、仅本机、解锁后可访问，不参与 iCloud Keychain 同步。
struct KeychainStore: Sendable {
    let service: String

    private func baseQuery(account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }

    func save(_ data: Data, account: String) throws {
        let query = baseQuery(account: account)
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法写入安全存储（\(status)）"])
        }
    }

    func load(account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法读取安全存储（\(status)）"])
        }
        return data
    }

    func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法移除安全存储项（\(status)）"])
        }
    }

    func deleteAll() throws {
        let status = SecItemDelete(baseQuery(account: nil) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法清理安全存储（\(status)）"])
        }
    }
}
