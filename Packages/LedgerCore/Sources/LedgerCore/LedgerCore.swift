import Foundation

/// 核心模块的版本/健康检查标识。
///
/// 注意：类型名不能叫 `LedgerCore`，否则会遮蔽同名模块，导致 `LedgerCore.Category`
/// 这类限定名解析到枚举而非模块。领域类型直接位于模块命名空间下。
public enum LedgerCoreInfo {
    /// 核心模块的脚手架版本标识，不是业务数据。
    public static let scaffoldVersion = "0.1.0"

    /// 用于健康检查/占位的标识文案。
    public static let moduleName = "LedgerCore"
}
