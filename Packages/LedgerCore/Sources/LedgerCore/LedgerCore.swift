import Foundation

/// LedgerCore 的模块入口占位。
///
/// 脚手架阶段只提供版本标识，用于验证 App target → 本地 Swift Package product 的链接、
/// `swift test` 以及 Xcode 测试 target 对同一份源码的引用。业务类型（金额、账户、交易等）
/// 由后续里程碑在本模块内新增，不要把 SwiftUI / UIKit 依赖引入本模块。
public enum LedgerCore {
    /// 核心模块的脚手架版本标识，不是业务数据。
    public static let scaffoldVersion = "0.1.0"

    /// 用于健康检查/占位的标识文案。
    public static let moduleName = "LedgerCore"
}
