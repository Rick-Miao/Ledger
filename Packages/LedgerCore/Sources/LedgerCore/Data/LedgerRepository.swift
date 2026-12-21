import Foundation

public enum LedgerRepositoryError: Error, LocalizedError, Equatable, Sendable {
    case simulatedFailure(String)
    case persistence(String)
    case invalidRecord(String)

    public var errorDescription: String? {
        switch self {
        case .simulatedFailure(let detail): return "模拟保存失败：\(detail)"
        case .persistence(let detail): return "保存账本失败：\(detail)"
        case .invalidRecord(let detail): return "无效记录：\(detail)"
        }
    }
}

public protocol LedgerRecordRepository: Sendable {
    func fetchAll() async throws -> [StoredRecord]
    func commit(upserts: [StoredRecord], deleting: [UUID]) async throws
    func replaceAll(with records: [StoredRecord]) async throws
}

/// 内存记录仓库：用于单元测试、SwiftUI 预览与故障注入。写入前整体校验，模拟中断不会留下半批。
public actor InMemoryRecordRepository: LedgerRecordRepository {
    private var recordsByID: [UUID: StoredRecord] = [:]
    private var failNextCommit = false
    private var failNextReplace = false
    private var commitCount = 0

    public init(initial: [StoredRecord] = []) {
        for record in initial { recordsByID[record.recordID] = record }
    }

    public func setFailNextCommit(_ fail: Bool) { failNextCommit = fail }
    public func setFailNextReplace(_ fail: Bool) { failNextReplace = fail }
    public func commitAttempts() -> Int { commitCount }

    public func snapshot() -> [StoredRecord] {
        Array(recordsByID.values)
    }

    public func fetchAll() async throws -> [StoredRecord] {
        Array(recordsByID.values)
    }

    public func commit(upserts: [StoredRecord], deleting: [UUID]) async throws {
        commitCount += 1
        if failNextCommit {
            failNextCommit = false
            throw LedgerRepositoryError.simulatedFailure("磁盘写入中断")
        }
        var next = recordsByID
        for record in upserts { next[record.recordID] = record }
        for id in deleting { next.removeValue(forKey: id) }
        recordsByID = next
    }

    public func replaceAll(with records: [StoredRecord]) async throws {
        commitCount += 1
        if failNextReplace {
            failNextReplace = false
            throw LedgerRepositoryError.simulatedFailure("替换数据集失败")
        }
        var next: [UUID: StoredRecord] = [:]
        for record in records { next[record.recordID] = record }
        recordsByID = next
    }
}
