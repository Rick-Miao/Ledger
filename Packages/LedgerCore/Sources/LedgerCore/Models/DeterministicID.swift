import Foundation
import CryptoKit

/// 从稳定业务键派生 UUID（SHA-256 截断并写入 RFC 4122 version 5 / variant 位）。
/// 用于系统账户、周期 occurrence、预算周期、预置分类等需要跨设备重放幂等的对象。
public enum DeterministicID {
    public static func uuid(_ key: String) -> UUID {
        let digest = SHA256.hash(data: Data(key.utf8))
        var bytes = Array(digest.prefix(16))
        // UUID version 5（名称型）与 RFC 4122 variant，确保是合法 UUID 且稳定。
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    public static func systemAccountID(kind: SystemAccountKind, currencyCode: String) -> UUID {
        uuid("ledger.systemAccount.\(kind.rawValue).\(currencyCode.uppercased())")
    }
}
