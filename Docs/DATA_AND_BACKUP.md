# 数据格式、备份恢复与导入导出

> 对应实现：`Packages/LedgerCore/Sources/LedgerCore/{ImportExport,Backup,Export,Data}`；本次验收实际结果见 [TEST_REPORT.md](TEST_REPORT.md)。本文件描述已实现/已测试的格式与操作语义，以及未验证边界。

## 1. 本地数据模型

- 单表（SwiftData `@Model`）`LedgerRecordEntity` + 封套 `StoredRecord`（无 SwiftData 关系、无唯一约束，兼容 CloudKit）。
- 关键字段：`recordID`（每次 revision 唯一）、`logicalID`（实体稳定 ID）、`entityType`、`datasetID`、`generation`、`revisionID`、`parentRevisionID`、`deviceID`、`createdAt`、`updatedAt`、`deletedAt`、`payloadVersion`、`payloadData`。
- `payloadData`：`RecordPayloadCodec` JSON（sortedKeys、日期 `.millisecondsSince1970`、UTF-8）。payload 实体包括交易、账户、类型/分组、分类、标签、交易对象、设置、dataset、模板、周期规则/事件、预算计划/周期、储蓄目标/分配、冲突、ImportBatch、NotificationRecord 等。
- **交易 revision DAG**：同 `logicalID` 的不可变 revision 以 `parentRevisionID` 串联；缺失父节点 = 待解析（不参与余额）；同父多分支 = 冲突，确定性选一个 winner 应用，其余候选保留并写入 `SyncConflict`。
- `dataset` 选择最高 `generation`；同代按 datasetID 升序。全量恢复/清空都会创建**新 datasetID** 与 `generation + 1`，避免旧代迟到记录复活。
- 所有金额是 `Int64` 最小货币单位；不使用 Double 做账务；日期按报表时区/日历规则；区间左闭右开。
- 数据/备份都不包含 Keychain 应用密码、设备密钥；**不是端到端加密**：CloudKit 私有库由 Apple 托管，本地文件受 iOS 文件保护，但导出/备份 JSON 文件本身不加密。

## 2. Ledger CSV（无损往返）

- 格式：UTF-8（可带 BOM）、CRLF、31 列固定 schema：
  `format, schema_version, transaction_id, ... , payload_json`。
- `format = ledger-csv`，`schema_version = 1`；`payload_json` 是权威数据（完整交易 payload），其他列是人工可读摘要/索引。
- 安全：对电子表格公式前缀（`= + - @` 等）做文本防注入（`'` 前缀）且自家导入可还原；不破坏原金额/日期/备注内容。
- 导入：`LedgerCSVImporter.detectFormat` 识别自家格式；`LedgerStore.prepareImport` 不写账、做重复/冲突/业务完整性校验；`commitImport` 一次事务写入交易 + 可选新建商家 + ImportBatch。
- 重复：同 logicalID / externalID 内容一致 → duplicate（默认跳过）；内容不同 → conflict，需显式 `keepExisting` / `importNew`（新 logicalID，外部 ID 冲突追加 `#import-<短ID>`）。
- 无 ID 的相似交易仅给候选，**不静默导入/不自动删原消费**，需显式决策。
- 无效行不入账；错误清单与待修正 CSV 可导出/分享；重导被拒行仍会按规则校验。
- 导入与预览都重跑 `TransactionIntegrityAuditor`、归档/引用/时间门槛；预览后账本改变会 `stalePreview`；同 requestID 重试幂等（返回既有 ImportBatch，`isReplay`）。

## 3. 通用第三方 CSV

- 必须显式配置 `GenericCSVMapping`：日期/账户/币种/金额/正负方向（不猜测）及可选类型、分类、标签、备注、商家、外部 ID、日期格式、小数分隔符等；未配置 → `requiresConfiguration`，不产生行。
- 只支持收入/支出；转账、校准、分账、退款、结算等复杂类型明确拒绝（不降级成普通收支）。
- 未知账户/分类/币种/类型冲突报错；未知商家默认留空待处理，可在提交时显式允许自动创建并关联。
- 日期使用显式导入时区（默认报表时区）；金额必须严格解析且方向一致。

## 4. JSON 完整备份

封套格式（`BackupCodec`）：

- `format = ledger.backup`、`schema_version = 1`、appVersion、createdAt、dataset/settings 元数据、records（wire DTO，payloadData 字符串）与 SHA-256 canonical checksum。
- 备份包含当前活动 dataset/generation 的全部记录（含历史 revision、墓碑、冲突、设置），不包含旧代记录，不包含 Keychain/密钥。
- 未知/前向 schema 版本拒绝；损坏/截断/checksum 不符拒绝；`BackupCodec.decodeAndVerify` / `prepareRestore` 返回 issues/warnings，不改账本。

### 4.1 本地备份目录与保留

- 默认 `Application Support/Ledger/Backups/`（`BackupFileStore.standard()`）；元数据 sidecar `index.json`。
- 命名：`auto-<yyyy-MM-dd>.json`（按报表时区自然日；同日变化原子覆盖当日）、`manual-<ts>-<rand>.json`、`pre-restore-<ts>-<rand>.json`。
- 自动备份默认启用，保留最近 `settings.backupRetentionCount` 份日备份（默认 7，UI 1–60），只清理自动备份；手工/恢复前备份不自动裁剪。
- `performAutoBackupIfNeeded`：关闭 → skippedDisabled；数据指纹没变 → skippedUnchanged / skippedAlreadyBackedUpToday；当日数据变化 → 原子替换当日 auto 文件；失败 → `.failed` 并保留旧备份和失败记录（不伪装成功）。
- App 启动/前台/数据变化/后台机会由 `AppRuntime` 触发；文件写入使用原子替换与 iOS 文件保护（`.completeFileProtection`，模拟器未实测保护等级）。

### 4.2 恢复

`prepareRestore(data:sourceName:cloudSyncEnabled:now:)`：

- 不抛、不写；返回 `RestorePreview`（canRestore、errors/warnings、备份/当前计数、比较、schema/checksum、云同步提示等）。错误/警告均保留可读信息。
- `commitRestore(preview, requestID, fileStore, cloudSyncEnabled, ...)`：
  1. 校验（过期 preview → `stalePreview`，不写任何东西）；
  2. 先写恢复前备份 `pre-restore`（失败即中止）；
  3. 计划新 datasetID / `generation + 1`，重写全部记录并 `repository.replaceAll`；
  4. 成功后重载投影/记录、清理加载错误与上次周期运行摘要；失败则保留旧账本与旧备份，同 requestID 重试幂等。
- 恢复后 CloudKit 会异步传播新 generation；若启用 CloudKit，结果标记 `.pendingCloudConfirmation` 并明确“尚未确认”，不宣称所有设备已同步。多设备并发恢复冲突未真机验证；建议恢复前先导出备份。

### 4.3 删除全部数据

- UI 影响范围 + 中文确认短语 + 二次 `confirmationDialog`；设置内需 `services.authorize`（应用密码/生物识别）；从锁屏“忘记密码”进入时（`isLockRecovery`）改用系统设备所有者验证，若设备未设置系统凭据则明确说明并仅允许短语+二次确认的降级路径。
- `store.deleteAllData(requestID, fileStore, cloudSyncEnabled, platformCleanup:)`：
  - 新空 dataset + `generation + 1`；重建默认设置（`onboardingCompleted = false`、自动备份开、CNY、当前设备时区/周首、保留 7）与默认类型/分组/分类；
  - 成功后清空 App 管理的全部本地备份（自动/手工/恢复前 + index）；
  - `platformCleanup` 清通知、Spotlight 入口、Widget 快照、Keychain 应用密码并关闭应用锁；返回值作为清理 note；
  - 失败保留旧数据与旧备份；同 requestID 重放不重复清空/不递增 generation。
- 云端删除为异步/未确认；外部已导出的 CSV/XLSX/PDF/JSON 副本不受控，UI 明示需用户自行删除。

## 5. 导出（报表，不是完整备份）

统一通过 `store.queryTransactions` 的过滤语义和 `export*` 编排（见 `LedgerStore+ImportExport.swift`）：

- **CSV**：可多币种或单币种；列包含完整明细与安全文本；无混币合计。
- **XLSX**：真实 OOXML+ZIP STORE，四表：账单明细、账户资金变动、分币种汇总、分类汇总（17 列/分币种含收入/收入冲回/净收入/支出/退款/净支出/结余；分类含一级/二级/父分类/毛额/冲减/净额）。金额以最小单位安全整数 numeric 写（≤ 2^53−1；超限保留精确文本列并警告），无公式；公式前缀文本做转义。空结果仍有表头。
- **PDF**：单币种必须显式选择；A4、CoreGraphics + CoreText（PingFang SC 优先 + CJK fallback），中文文本/分页/重复表头/页码/页眉页脚；可选明细、图表、时间粒度。20k 全明细约 803 页（合理但大，UI 可选摘要）；超长单元格文本 2–3 行后省略，完整内容以 XLSX/CSV 为准。
- 所有导出：预览行数/范围/币种；敏感提示；`services.authorize` 后才生成；写临时受保护文件后通过 ShareLink/系统分享；条件变化/重新生成/离开后清理；不包含密码/Keychain。导出文件不含完整备份可恢复的全部历史 revision。
- 校验证据：CSV/XLSX/PDF 编排与导出测试通过；openpyxl 990 checks、unzip/xmllint/PDFKit 实测（见 TEST_REPORT）；**Excel/Numbers GUI 实开与真实打印未验证**。

## 6. CloudKit 与数据隔离

- 真机签名构建使用单 `ModelConfiguration` + `.private("iCloud.com.rickmiao.Ledger")`；所有字段有默认/可选、无关系/唯一约束。
- **自己手机个人版**：免费个人开发团队不支持 iCloud/CloudKit，使用 `Scripts/install-personal-device.sh` 构建 `LEDGER_LOCAL_ONLY` 个人版（仅本机 `LedgerLocal`，保留 App Group/Widget、本地备份与导出）；不会同步云端。已实际安装并启动在物理 iPhone 17 上（见 TEST_REPORT §4.1）。
- 启动：若 CloudKit 容器初始化失败，回退独立 `LedgerLocal` 库（不删除旧库、不改名复用），回退原因在同步状态页显示；模拟器临时构建默认本地库（避免无签名权限时后台崩溃），`--enable-cloudkit` 可显式尝试。
- `SyncMonitor` 只依据 `CKContainer.accountStatus` 与 `NSPersistentCloudKitContainer.eventChangedNotification` 展示：未登录/受限/暂时不可用 → 仍可本机记账；只有近期真实成功的 export/import 事件才显示“最近上传/拉取成功”；不提供假同步开关。
- 账号切换风险：不同 iCloud 账号的数据不会自动合并；切换前导出完整备份，恢复使用新 generation；**真实双设备策略/冲突合并/云端删除未验证**。
- Widget 通过 App Group 只读带时间戳快照；默认不含金额，仅在设置明确允许且未隐藏、未锁定时写/显示；同时读取共享隐藏/锁定标志立即遮挡；快照过期/安全空态提示；锁屏 Widget 仅“记一笔”入口，不含任何财务数据。
- App Intents/Siri 仅打开草稿/目标页面，不直接写账；通知默认最小披露（“有待处理账单/预算提醒”等，不含金额/商家/备注/账户名）；Spotlight 仅索引“记一笔/账单/账户/统计/模板”等功能入口标题，不索引交易内容。
- 全量删除后的云端对象由 CloudKit 异步处理；未登录/无网络不会阻塞本地清空，状态页/完成页如实提示“云端待确认”。

## 7. 已知限制与后续建议

- 备份/导出文件**不加密**；分享前 UI 提示，请自行安全保管。
- `ImportBatch`/`NotificationRecord`/`SyncConflict` 等辅助实体不会出现在导出报表中（只随完整 JSON 备份/本地账本）。
- 多设备同时编辑同一交易/预算/周期实例的云端收敛未真机验证；本地确定性合并规则见 ARCHITECTURE。
- 多币种报表不做汇率折算；PDF 强单币种；CSV/XLSX 多币种时各币种独立汇总，不混币合计。
- 跨币种转账两端金额由用户分别填写（不自动汇率、不联网取汇率）；`MoneyMath.referenceRate` 仅作 Decimal 展示参考。
- 分类/标签管理排序按启用/已归档分区各自排序；全局拖拽未实现为跨分区交换。
- Excel/Numbers 打开、打印、分享到 Files 需人工在真实环境补验（T23 等）。
