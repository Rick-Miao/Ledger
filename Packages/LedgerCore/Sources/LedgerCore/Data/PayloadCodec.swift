import Foundation

/// StoredRecord.payloadData 的唯一编码约定（备份、导入与 SwiftData 持久化共用）。
///
/// 规范：JSON；对象 key 排序；日期用 `millisecondsSince1970`；UTF-8 无 BOM。
/// 这样相同业务 payload 的字节表示稳定，可供校验/比较；解码仍以模型为准。
public enum RecordPayloadCodec {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try makeEncoder().encode(value)
    }

    public static func encodeString<T: Encodable>(_ value: T) throws -> String {
        let data = try encode(value)
        guard let string = String(data: data, encoding: .utf8) else {
            throw EncodingError.invalidValue(value, .init(codingPath: [], debugDescription: "payload 不是合法 UTF-8"))
        }
        return string
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try makeDecoder().decode(type, from: data)
    }

    public static func decodeString<T: Decodable>(_ type: T.Type, from string: String) throws -> T {
        guard let data = string.data(using: .utf8) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "payload 字符串无法编码为 UTF-8"))
        }
        return try decode(type, from: data)
    }
}
