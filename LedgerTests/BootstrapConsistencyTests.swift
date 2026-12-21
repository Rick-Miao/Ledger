import Foundation
import Testing
@testable import LedgerCore

@Suite("引导默认分类与系统常量一致性")
struct BootstrapConsistencyTests {
    @Test("默认未分类分类的确定性 ID 与公开常量一致，且为对应方向的系统分类")
    func unclassifiedConstantsMatchDefaultCategories() {
        let categories = LedgerBootstrap.defaultCategories()
        let expense = categories.first(where: { $0.id == LedgerBootstrap.expenseUnclassifiedCategoryID })
        let income = categories.first(where: { $0.id == LedgerBootstrap.incomeUnclassifiedCategoryID })
        #expect(expense?.direction == .expense)
        #expect(expense?.isSystem == true)
        #expect(expense?.name == "未分类")
        #expect(income?.direction == .income)
        #expect(income?.isSystem == true)
        #expect(income?.name == "未分类")
        #expect(expense != nil)
        #expect(income != nil)
    }
}
