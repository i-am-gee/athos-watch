# Athos「只记答应的事」Round 2 独立审查报告

**验收结论：需整改（REJECTED）。**

本轮整改已经解决了第一轮的多个具体复现样例，真实 `WatchLedger` 也已进入回归测试。但仍存在自动撤销有效承诺、历史提醒批量导出、手机重启后账本无法恢复、跨版本快照解码失败等发布阻断问题。

**不建议进入发布阶段。**

本次严格按照只读要求执行。已核对设计文档、第一轮报告、`HANDOFF.md` §5.15、指定源码、必要关联源码、测试断言及六张更新截图。未修改文件、读取密钥、执行测试或构建、调用外部服务、提交、推送或发布。

下文复现均为源码静态推导。开发方提供的测试通过数量及构建结果作为自测记录采纳，未经本次独立执行确认。

---

# 一、验收结果总览

## 1.1 第一轮缺陷关闭情况

采用以下判定标准。

- **CLOSED**：第一轮要求已有充分源码及针对性断言支持。
- **PARTIAL**：原复现样例已有改善，但仍存在同类缺陷或验收缺口。
- **OPEN**：仍能从当前代码推导出违反验收条件的路径。

| 原严重度 | CLOSED | PARTIAL | OPEN | 合计 |
|---|---:|---:|---:|---:|
| P0 | 0 | 3 | 2 | 5 |
| P1 | 0 | 7 | 1 | 8 |
| P2 | 1 | 4 | 0 | 5 |
| **合计** | **1** | **14** | **3** | **18** |

这里采用严格关闭标准。PARTIAL 不代表整改没有价值，表示当前证据尚不足以关闭整个原缺陷。

## 1.2 本轮最重要的剩余风险

| 优先级 | 缺陷 | 直接影响 |
|---|---|---|
| P0 | 缺少语义对应关系仍可自动撤销 | 有效承诺消失，联动删除系统提醒 |
| P0 | 日期纠正绕过独立支持保护 | 多段证据被错误覆盖 |
| P0 | 提醒映射单独丢失仍可能批量导出 | 历史承诺写入 Apple 提醒事项 |
| P0 | 用户修改的部分字段不受删除保护 | 用户自行维护的提醒数据丢失 |
| P0 | 手机重启后仅恢复游标，未恢复账本 | 相同序号快照被拒，首页可能长期为空 |
| P0 | 旧回执及旧账本实例可绕过顺序保护 | 手机状态回退，提醒同步处理错误快照 |
| P0 | 新 `.dueCorrected` 无旧端兼容编码 | 旧手机可能无法解码整份快照 |
| P1 | 恢复后来源链失效、连续纠正丢失 UUID | 后续修订无法正确对账 |
| P1 | 提醒任务取消和重新开启存在竞争 | 过期任务写入、重复调度 |
| P1 | 主体、语气及改期识别仍有边界误判 | 普通对话进入正式账本 |

---

# 二、P0 阻断缺陷逐项复验

## P0-01　空稿、无关稿及修订撤销保护

**结论：OPEN**

### 已整改

- `Sources/Link/WatchLedger.swift:445` 已加入完整、无缺口、有内容门禁。
- `WatchLedger.swift:395–423` 已引入时间覆盖计算。
- `Shared/Domain/ExtractionRecord.swift:44–56` 已先比较时间重叠，再判断语义。
- FIX01、FIX02、FIX03 已增加真实账本断言。

### 剩余缺陷 P0-R01：时间覆盖被直接当成语义推翻证据

**文件位置**

`Sources/Link/WatchLedger.swift:484–503、553–577`  
`WatchLedger.reconcileRevision`、`covers`

当前流程为：

1. 新稿不存在匹配旧语义的子句。
2. 新稿时间区间覆盖旧记录至少一半。
3. 没有其他保护。
4. 将原承诺标记为 `.superseded`。

仍然没有验证明确语义推翻或可靠的一一对应。

**静态复现**

| 版本 | 时间区间 | 输入 |
|---|---|---|
| rev1 | 0–3 秒 | 我周五发报价 |
| rev2 | 0–3 秒 | 今天办公室有点冷 |

rev2 完整、无缺口、有文字，时间覆盖率为 100%。旧语义不再匹配，最终能够进入 `setStatus(.superseded)`。

FIX03 使用的是新旧时间区间完全不重叠的输入，未覆盖此风险。

另外，`covers` 将空白 chunk 的时间也纳入覆盖计算。只要其他位置有非空文字，全局 `hasContent` 就成立。

**期望**

必须证明新稿与旧原话可靠对应。无法可靠对应的无关文字、拆句、合句、局部空白均保留原账。

**整改建议**

- 将时间覆盖作为候选筛选条件。
- 增加动作、对象、主语、语气及上下文对应判定。
- 对多对一、一对多以及空白覆盖采取保守策略。
- 增加同时间无关稿、局部空白稿和模糊拆合句测试。

**补充说明**：实际代码使用 `overlap / shorter >= 0.5`，即重叠比例达到 50%，与设计文档一致。整改说明中的“≥0.5s”描述不准确。

---

## P0-02　独立支持证据与跨段关联

**结论：PARTIAL**

### 已整改

- `CommitmentMerger.swift:134–136` 返回 `.supported(commitmentID:)`。
- `WatchLedger.swift:353–354` 保存支持索引。
- `WatchLedger.swift:553–569` 支持跨段检索。
- `Tests/watch/main.swift:934–948` 已执行 A、B 两段支持后否定 A 的真实对账。

第一轮原始 R-A13 样例已有充分静态证据支持。

### 剩余缺陷 P0-R02：日期纠正优先于其他支持证据检查

**文件位置**

`Sources/Link/WatchLedger.swift:520–569`  
`WatchLedger.reconcileRevision`

日期纠正发生在 `otherSupport` 计算之前。纠正成功后，还会执行：

```swift
where otherIndex != corrected.recordIndex
    && extractionIndex[otherIndex].commitmentID == commitmentID
```

并将这些索引全部标记为已经对账。

**静态复现**

1. A 录音「我周五发报价」，创建 X。
2. B 独立录音「我周五发报价」，支持 X。
3. A 完整修订为「我周六发报价」。
4. A 的日期纠正直接将 X 改到周六。
5. B 的周五支持索引也被标记为已对账。

B 仍明确支持周五，但当前实现已经失去这条保护证据。

**期望**

存在独立支持时，不得仅凭 A 的日期变化改写所有来源共同支持的原承诺。

**整改建议**

将 `otherSupport`、候选唯一性和后续独立更新校验统一放到纠正、恢复、撤销之前。索引失效应限定到被本次修订明确替换的来源。

### 关联缺陷：已经失效的支持关系不能重新激活

`WatchLedger.swift:205–213、259–269、567–569`

A 被否定、B 继续支持时，A 索引被标记已对账。如果 A 后续恢复原陈述，历史原话去重可能跳过重新入账，而 X 仍然 active，也不会进入 superseded 恢复分支。

此后 B 再被否定，X 可能被错误撤销。

建议补充 A、B 双来源交替推翻及恢复的四至五版本测试。

---

## P0-03　旧手表、历史基线与账本实例绑定

**结论：OPEN**

### 已整改

- `Phone/Data/PromiseStore.swift:192–195` 已阻止旧规则快照进入自动同步。
- `ReminderSyncCoordinator.swift:92–97` 有第二层能力校验。
- `ReminderSyncEngine.swift:233–244` 有第三层校验及账本实例切换处理。
- 映射解码失败、缺少 ledgerID 时会重建基线。

### 剩余缺陷 P0-R03：映射文件单独缺失时仍会批量导出

**文件位置**

`Shared/Domain/ReminderSyncEngine.swift:177–199`  
`ReminderSyncEngine.restore()`

关键代码：

```swift
var corrupted = false
if let data = loaded.mappingData {
    if let decoded = try? JSONDecoder().decode(...) {
        mapping = decoded
    } else {
        corrupted = true
    }
}
```

后续只判断：

```swift
if corrupted || ledgerID == nil {
    ...
    needsBaseline = true
}
```

当映射不存在时，`corrupted` 仍然是 false。

**静态复现**

持久化状态满足以下组合：

```text
mappingData   = nil
needsBaseline = false
ledgerID      = 当前有效账本 ID
```

恢复后：

- `mapping` 为空。
- `needsBaseline` 仍为 false。
- 当前快照 ledgerID 相同，不触发实例变化。

历史 active 全部可能进入 `.create`。原本从未导出的历史事项没有 marker，会实际创建系统提醒。

**FIX14 漏测了这个组合。**

`Tests/promises/main.swift:1531–1548` 实际覆盖的是：

- 映射存在但无法解码。
- 映射存在但账本 ID 缺失。

没有覆盖映射缺失、其他持久化字段仍然存在的情况。

**整改建议**

- 映射缺失、解码失败、实例缺失、状态字段组合不一致均退回基线。
- 将 mapping、needsBaseline、ledgerID 和对应快照序号统一编码为一个版本化持久化对象。
- 直接增加上述三字段组合的失败注入测试。

### 关联风险：旧包装账本实例 ID 尚未立即稳定

`Sources/Link/WatchLedger.swift:866–879`

旧包装账本缺少 ID 时：

```swift
ledgerInstanceID = stored.ledgerID ?? UUID()
```

该加载分支未立即将新 ID 持久化。首次业务提交前反复重启，可能产生不同实例 ID，导致手机重复建立基线或丢失已有映射关联。

---

## P0-04　用户修改过的系统提醒保护

**结论：PARTIAL**

### 已整改

`ReminderSyncEngine.swift:341–352、366–387、411–424` 已校验来源标记、URL 和指纹。

`ReminderSyncPolicy.swift` 的指纹已覆盖标题、分钟级日期、备注、URL、完成状态及闹钟摘要。

FIX16 对第一轮提出的备注、闹钟、URL、完成状态进行了有效的替身测试。

### 剩余缺陷 P0-R04：部分重要用户修改仍无法识别

**文件位置**

- `Phone/Services/ReminderWriter.swift:39–48、184–200`
- `Shared/Domain/ReminderSyncEngine.swift:27–47、411–426`
- `Shared/Domain/ReminderSyncPolicy.swift:44–68`

当前远端快照没有包含以下可修改信息：

- 所属提醒列表。
- 优先级。
- 重复规则。
- 地点。
- 闹钟的地理位置及触发条件等更完整信息。

**静态复现**

1. Athos 创建一条提醒。
2. 用户只修改优先级，其他已采集字段不变。
3. Athos 将原承诺移除。
4. 当前指纹完全一致。
5. 引擎允许执行 `remote.remove`。

用户编辑后的提醒仍存在被删除的路径。

是否所有上述编辑都会保留原 EventKit identifier，需要真机验证。但源码层面没有对应保护。

**期望**

只有能够证明用户未修改的 Athos 提醒才允许自动删除。

**整改建议**

- 扩展远端快照及删除指纹，至少纳入列表标识、优先级、重复规则、地点。
- 删除前再次验证完整远端对象。
- 对无法可靠读取或比较的字段采取保留策略。
- 增加只修改单一字段后的删除保护测试。

### 关联风险：用户自行删除后可能重新创建

`ReminderSyncEngine.swift:411–417`

在 `.remove` 路径中，如果远端已经不存在，直接删除本地映射。

当 `.superseded` 承诺后续恢复为 active 时，同一 UUID 就可能重新进入 `.create`，违反用户自行删除后不自动重建的要求。

建议保留区分用户删除与 Athos 主动移除的持久化记录。

---

## P0-05　关键测试真实性与验收覆盖

**结论：PARTIAL**

### 已整改

- `Makefile:37–40` 已编译真实 `WatchLedger.swift`。
- `Tests/watch/main.swift:844–1121` 已执行真实生产账本测试。
- 原 R-A14 无条件 `true` 断言已移除。
- FIX10 已使用实际目录权限变化模拟写入失败。
- FIX11 已重新初始化账本并验证静音稿重发。
- `Tests/promises/main.swift:1756–1763` 已实际调度并等待提醒引擎测试结束。

本轮测试可信度明显提高。

### 剩余问题

| 验收项 | 当前证据 | 缺失内容 |
|---|---|---|
| R-A01 | Watch 测试验证同句重复 | 设计要求的闲聊→新增明确承诺仍未在真实修订入口验证 |
| R-A05 | FIX08 验证单次纠正 | 连续纠正、独立支持及歧义保护 |
| R-A12 | 验证两条变一条 | 时间区间及模糊拆合句保护 |
| R-A14 | FIX10 验证空账本、零推送、重试 | 原有非空账本、来源索引、序号、已处理集合完整恢复 |
| C01 | 旧纯快照解码 | 真实 formatVersion 2 包装账本 |
| C05 | 旧 active 状态 | 真实人工确认修订历史 |
| C10 | 部分基线恢复 | 映射单独缺失 |
| C11 | 存在保护源码 | 账本损坏及备份失败注入 |
| C12 | 纯 Gate 判断 | 手机重启后的账本恢复及过期回执 |
| U13–U16 | 可注入提醒引擎 | 协调器任务竞争、生产 EventKit 行为 |

### 是否仍存在恒真断言

在本次重点检查范围内，未发现与原 R-A14 同性质的无条件恒真验收断言。

以下两处虽然写有 `true`，但有真实前置分支及失败分支：

- `Tests/promises/main.swift:588–592`
- `Tests/promises/main.swift:1251–1255`

例如 FIX20-2 只有实际返回 `.dueUpdated` 才进入成功分支，因此不能将其认定为恒真。

不过，部分断言仍然过弱，详见第五节。

---

# 三、本轮新增的 P0 回归

## P0-R05　手机重启后账本可能长期为空

**关联原缺陷：P1-07，本轮建议升级为 P0。**

**文件位置**

- `Phone/Data/PromiseStore.swift:13、43–85、99–139`
- `Shared/Transport/LinkProtocol.swift:121–135、161–179`

手机启动时：

```swift
@Published private(set) var ledger = CommitmentLedger()
```

随后从 UserDefaults 恢复序号、生成时间和账本实例 ID，但没有恢复对应的业务账本快照。

顺序策略要求：

```swift
return incomingSequence > lastSequence
```

**静态复现**

| 步骤 | 状态 |
|---|---|
| 1 | 手机已经收到 A 账本 sequence=20，包含 7 条承诺 |
| 2 | 手机 App 退出并重新启动 |
| 3 | 游标恢复为 A/20，内存账本为空 |
| 4 | 手表回传当前完整快照 A/20 |
| 5 | 相同序号被 Gate 忽略 |
| 6 | 手机仍然为空，直到手表发生下一次业务提交 |

`hasReceivedSnapshot` 虽然初始化为 false，但没有参与 Gate 的首次恢复判断。

此问题还会影响提醒同步崩溃恢复。游标已保存但同步任务尚未执行完毕时，重启后相同快照无法再次进入协调器。

**期望**

重启后能够恢复当前权威账本，同时拒绝低序号历史数据。

**整改建议**

优先将完整快照与对应游标一致持久化。也可为首次恢复引入独立决策，允许同实例、同序号完整快照恢复尚未初始化的内存账本，并单独控制提醒同步幂等性。

---

## P0-R06　匹配回执可以放行低序号快照，旧实例可以重新覆盖当前账本

**文件位置**

`Shared/Transport/LinkProtocol.swift:166–193`  
`Phone/Data/PromiseStore.swift:117–139、159–195`

关键代码：

```swift
guard ordered || ledgerChanged || ackMatches else {
    return .ignore
}
```

### 场景一：低序号回执导致业务回退

1. 当前手机已应用 sequence=12。
2. 某条 pending command 尚未结束。
3. 收到 sequence=11，携带匹配的 commandID。
4. `ackMatches == true`。
5. 整份 sequence=11 快照被应用。
6. `nextCursor` 同时将序号写回 11。

可能导致已完成事项恢复 active、日期回退，并把旧状态交给提醒引擎。

### 场景二：旧账本实例重新覆盖当前账本

```text
A/100 → B/1 → 延迟到达的 A/99
```

最后一份快照只要 ledgerID 不同，就会再次被判定为账本切换，允许覆盖 B。

没有已退役实例记录，也没有可信换表事件或重新绑定证明。

### 场景三：旧协议快照与新协议游标混用

缺少 ledgerID 的旧快照可以通过生成时间判断进入账本，但 `nextCursor` 保留之前的 ledgerID 和序号。

随后再接入新账本时，可能出现跨协议共用错误游标的情形。

**整改建议**

将当前统一 `.apply` 拆分为不同决策：

```swift
applyBusinessSnapshot
applyReceiptOnly
restoreInitialSnapshot
acceptConfirmedLedgerChange
ignore
```

- 低序号永远不能替换业务账本。
- 同序号回执只结束对应操作并更新必要传输信息。
- 回执同时绑定账本实例和目标承诺。
- 账本切换需要可靠的重新绑定依据。
- 新旧协议的游标状态独立管理。

---

## P0-R07　新增 `.dueCorrected` 破坏旧手机快照解码兼容

**违反设计 §4.3。**

**文件位置**

- `Shared/Domain/Commitment.swift:49–57`
- `Shared/Domain/CommitmentLedger.swift:245、271、319–323`
- `Sources/Link/WatchLink.swift:483–503`
- `Shared/Transport/LinkProtocol.swift:81–118、326`

已对照当前工作区和该文件 HEAD 版本。

旧版 `RevisionChange: Codable` 包含：

```swift
case created
case dueChanged
case strengthChanged
case confirmed
case statusChanged
```

本轮新增：

```swift
case dueCorrected(from: Date?, to: Date?)
```

当前快照直接序列化全部 commitment 和 revision，新枚举值会进入跨端负载。

Swift 自动合成的旧版 Codable 枚举没有处理未知 case 的能力。

**静态复现**

1. 新手表发生一次日期识别纠正。
2. 某条 commitment 的 revisions 包含 `.dueCorrected`。
3. 手表向旧手机发送完整快照。
4. 旧手机无法解码该 revision，可能导致整个 `LedgerSnapshot` 解码失败。
5. 后续快照继续包含历史纠正记录，持续影响同步。

新增可选 `ledgerID` 等字段本身可以兼容旧解码器，但新增枚举 case 属于另一类协议兼容问题。

**整改建议**

保留内部 `.dueCorrected` 的设计，同时增加兼容传输方案，例如采用旧端已知的变化编码加可选纠正标记，或者按对端能力生成兼容快照。

必须增加新手表编码、旧版本真实模型解码的双向协议测试。

---

# 四、P1 高严重度缺陷逐项复验

## P1-01　主体识别和动作完整性

**结论：PARTIAL**

**位置**

`Shared/Domain/PromiseParser.swift:90–124、153–218、254–295、359–389`

第一轮列出的七个主要样例已有相应规则和 FIX19 支持。

但当前 `isExecutableAction` 仍以长度和动词包含为核心。

| 输入 | 静态风险 | 期望 |
|---|---|---|
| 我想看电影 | 命中「想」「看」 | 普通愿望，忽略 |
| 我正在整理合同 | 命中「整理」 | 当前状态，忽略 |
| 我的工作是整理合同 | 主体以「我」开头且包含动作 | 职责陈述，忽略 |
| 我们公司说：我明天发报价 | 转述前缀包含「我」，泛化规则失效 | 转述，忽略 |
| 我明天处理困难问题 | `stateMarkers` 包含「困」 | 明确行动，应允许 |

**整改建议**

区分未来承担、愿望、正在发生、身份职责及其他人转述。避免使用「累」「困」等单字符直接覆盖整个句子的有效行动。

---

## P1-02　句组作用域及主语继承

**结论：PARTIAL**

**位置**

- `CommitmentMerger.swift:55–91`
- `CommitmentLedger.swift:59–100、156–160`
- `PromiseParser.swift:279–285`

已实现句末分组、跨句重置继承，以及转述、假设、疑问的整句排除。

### 剩余问题

`scopeExclusion` 没有覆盖全部征询和保留语气。

例如：

> 要不我明天整理合同，然后我周五发报价。

第一子句因「要不」被排除。第二子句重新显式出现「我」，仍有机会被当成正式承诺。

另外：

> 我明天整理合同，然后小李发报价。

`subjectEvidence` 对「小李」开头的普通陈述没有普遍的其他主体判断，后半句可能继承前半句的本人主体。

连接词切分仍使用：

```swift
trimmed.allSatisfy { $0.count >= 2 }
```

没有落实两侧行动独立性判断。

**整改建议**

- 将征询作用域纳入整句判定。
- 识别新出现的姓名、职务等明确其他主语。
- 只有后续子句确实缺少主语且行动独立时才允许继承。

---

## P1-03　语义键、问号及修订去重

**结论：PARTIAL**

**位置**

- `WatchLedger.swift:205–269、629–645`
- `ExtractionRecord.swift:44–79`

第一轮问号丢失问题已得到有效改善，FIX05 也验证了问句原话和最终恢复。

剩余问题包括：

1. 日期特征使用字符集合，丢失顺序和重复次数。例如「12号」与「21号」集合相同。
2. 语义匹配没有对相关人及动作对象执行同等级冲突判断。
3. 对账使用 `newClauses` 的文本信息，没有统一复用解析后的整句排除结果。
4. 历史原话重复会直接跳过，即使其原先所属语境发生变化。

典型场景为：

> rev1「我明天整理合同，然后周五发报价」  
> rev2「我明天整理合同，然后周五发报价可以吗」

整句提取会被排除，但第一子句在对账语义键中仍然存在，可能导致旧的第一条承诺被保留。

**整改建议**

修订对账使用包含已解析意图、作用域、对象、解析日期和时间范围的结构化证据。文本相似度仅承担辅助匹配。

---

## P1-04　已完成、已移除来源保护

**结论：PARTIAL**

**位置**

- `WatchLedger.swift:231–257、375–391、745–749`
- `CommitmentLedger.swift:123–154`

FIX06、FIX07 已覆盖第一轮的完成后改写、移除后同源重转和新录音重新承担。

### 剩余风险：保护粒度过大，整句新事项被吞掉

`suppressesResolvedPiece` 接收 `key`，但函数内部没有使用该参数。

实际判断仅依赖：

- 同段。
- 用户操作过。
- 旧 revision。
- 时间重叠。

**静态复现**

1. rev1「我周五发报价」。
2. 用户完成。
3. rev2「我周五发报价，然后我周六交报告」。

如果整句时间覆盖旧来源，整句会在 `ingestDetailed` 前进入 `appendIgnoredUtterance`，新增的交报告事项也无法创建。

`perform` 还会将该 UUID 的全部索引标记为 `userOverridden`，包含历史支持和改期来源，进一步扩大误挡范围。

**整改建议**

按子句进行同源保护，结合动作、对象及时间区间。保留已完成事项，同时允许同一录音修订新增独立承诺。

---

## P1-05　日期纠正、恢复和连续来源链

**结论：PARTIAL**

**位置**

- `WatchLedger.swift:448–480、505–550、583–616`
- `CommitmentLedger.swift:233–272`
- `Commitment.swift:156–163、184–191`
- `WeeklyReview.swift:71–78`

`.dueCorrected` 单独建模是合理的，正常识别纠正已不增加 `rescheduleCount`。

但发现四项剩余缺陷。

### ① 恢复后所有来源索引均被关闭

恢复成功后执行：

```swift
extractionIndex[otherIndex].reconciledRevision = incoming
```

候选筛选又要求：

```swift
record.reconciledRevision == nil
```

静态序列：

```text
rev1 陈述 → active
rev2 问句 → superseded
rev3 陈述 → 恢复 active
rev4 否定 → 缺少有效对账候选
```

FIX05 停在 rev3，未继续验证 rev4。

### ② 连续两次日期纠正无法保证原 UUID

日期纠正入口仅允许：

```swift
if record.decision == .created
```

第一次纠正之后，新索引是 `.corrected`，后续不再进入该纠正分支。

```text
rev1 明天发报价
rev2 周五发报价
rev3 周六发报价
```

第三版可能新建另一条承诺并撤销旧 UUID。

### ③ 被推翻的改期仍污染业务统计

`restoreDue` 追加 `.dueCorrected`，原 `.dueChanged` 仍保留。

`rescheduleCount` 和 `WeeklyReview` 继续统计该 `.dueChanged`。

FIX09 只验证恢复原日期及 active，没有验证被推翻的改期是否从有效业务统计中排除。

### ④ 纠正和恢复时间可能破坏后续判断

`Commitment.apply` 使用：

```swift
updatedAt = max(updatedAt, time)
```

日期纠正可能使用与原承诺完全相同的录音时间，导致业务变化后 `updatedAt` 不变。

`restoreDue` 又使用 `Date()`，可能把实际较早发生、稍后补转的有效改期排除。

**整改建议**

- 每次纠正和恢复后保留新的有效来源索引。
- 支持 `.created` 和 `.corrected` 连续对账。
- 为撤销的改期建立可识别的失效关系。
- 独立管理录音发生时间、业务修改版本和提交时间。
- 补充四版本及以上连续修订测试。

---

## P1-06　改期匹配与对象过滤

**结论：PARTIAL**

**位置**

- `CommitmentMerger.swift:146–202`
- `PromiseParser.swift:78–79、183–185、391–409`

已完成：

- 评分前过滤 `updatedAt`。
- 普通去重排除明确相关人冲突。
- 「改一下」移出改期词表。
- 599 秒和 601 秒边界样例。

仍存在「改成」被过宽识别的问题。

例如：

> 我明天把合同改成电子版。

句中有日期和「改成」，直接进入 `.reschedule`。没有匹配目标时被忽略，原本明确的修改合同事项可能漏记。

动作提取也会无条件移除改期词，导致内容识别进一步失真。

**整改建议**

识别改期词与目标日期之间的语法关系。补齐 0.60、0.15、600 秒、0.5 秒的等值和两侧组合断言，以及不合格候选阻挡合格候选的回归。

---

## P1-07　跨端锚点、回执与游标

**结论：OPEN，部分风险升级为 P0。**

**位置**

- `WatchPolicy.swift:163–190`
- `WatchLedger.swift:671–758`
- `LinkProtocol.swift:121–195`
- `PromiseStore.swift:62–195、243–274`

正向整改已有证据：

- 手表锚点比较毫秒时间。
- 旧指令有 0.5 秒保守保护。
- 拒绝指令回推当前快照。
- 超时明确解除 pending。
- 普通非匹配回执不会直接清除全部 pending。

仍有前述 P0-R05、P0-R06。

另外还有两项风险。

### 日期纠正后旧锚点可能继续有效

日期修改发生在相同录音时间，`updatedAt` 可能没有变化。旧手机指令及手表旧确认框仍可能通过时间校验。

建议采用独立递增的承诺业务版本。

### 单一回执字段无法可靠处理多条并发命令

`WatchLedger` 只保留 `lastHandledCommandID`。

手机允许针对不同承诺同时提交操作。手表连续处理两条命令，若第一份快照被后续应用上下文合并覆盖，手机只收到第二条回执。

第一条即使已经完成，也可能因为快照带有其他非空回执而无法经过旧端兼容分支，最终错误超时。

建议支持有限的已处理命令集合，或者使用独立命令回执传输。

---

## P1-08　提醒协调器的关闭、重试与崩溃恢复

**结论：PARTIAL**

**位置**

- `Phone/Services/ReminderSyncCoordinator.swift:45–126`
- `Shared/Domain/ReminderSyncEngine.swift:233–338、441–499`
- `Phone/Data/AppSettings.swift:91–102`

已完成查询失败和不存在的部分区分、marker 找回、异步查询后开关检查、短动作不再回退原话。

剩余问题如下。

| 风险 | 源码证据 | 整改建议 |
|---|---|---|
| 已取消任务清理新任务 | `stop()` 立即置 `task=nil`，旧任务结束后再次无条件置 nil | 使用任务代次，仅当前任务可清理自身 |
| 查询期间切换账本 | `runPass` 等待后只校验开关和取消 | 写入前校验当前账本实例和快照版本 |
| 重新开启期间仍可能执行旧基线 | 开关先变为 true，授权 await 完成后才 arm baseline | 开启时立即进入禁止导出的初始化状态 |
| 无默认列表缺乏直接重试 | `canRetry: resolved == Notice.failed`，未包含 `noCalendar` | 提供重试及设置引导 |
| 多条失败相互覆盖 | 单个 `failureNotice` 在循环中反复赋值 | 记录逐项失败及聚合结果 |
| 查询单项失败仍可能被当作用户删除 | `remote.item` 只有可选返回值 | 区分不存在、无权限和读取异常 |
| 写入期间权限失败不完整处理 | `handle(.denied)` 仅返回文案，`resolvePermission` 原样返回 | 一致关闭开关并中止本轮 |
| 重试前可能显示已同步 | `prepareRetry` 将 `.failed` 直接改为 `.synced` | 使用明确待重试状态 |

### 典型任务竞争路径

```text
任务 A 正在等待 marker 查询
用户关闭开关，取消 A，task 置空
用户重新开启，启动任务 B
A 返回，执行 self.task = nil
新快照到达，启动任务 C
B、C 可能同时等待同一 marker 查询
```

两个轮次均可能在远端尚未创建时取得空查询结果，随后分别创建。

`@MainActor` 能避免同步代码段同时执行，但不能消除跨 `await` 的任务交错。

FIX17 使用同步回调改变布尔值，尚不能验证以上协调器竞争。

---

# 五、FIX01–FIX20 回归验收矩阵

以下结论评价当前断言能否证明第一轮第八节要求，不代表本次实际运行通过。

| ID | 结果 | 测试源码位置 | 核对意见 |
|---|---|---|---|
| FIX01 | CLOSED | watch:899–908 | 真实账本验证完整空稿保留 active、版本推进 |
| FIX02 | CLOSED | watch:910–919 | 真实 gaps 输入及 active 保护 |
| FIX03 | CLOSED | watch:921–932 | 验证不重叠时间段保留，未涵盖同时间无关稿 |
| FIX04 | CLOSED | watch:934–948 | A/B 独立支持、否定 A、UUID 保持 |
| FIX05 | CLOSED | watch:950–967 | 三版陈述、问句、恢复及原话问号已验证 |
| FIX06 | CLOSED | watch:969–983 | 完成后改写，验证总数和零新增 active |
| FIX07 | CLOSED | watch:985–1004 | 验证同段不恢复及新录音可创建 |
| FIX08 | PARTIAL | watch:1006–1029 | 验证 UUID 和次数，未直接验证来源链，未断言精确周五日期 |
| FIX09 | PARTIAL | watch:1031–1048 | 验证安全恢复，缺不能恢复分支和有效改期统计 |
| FIX10 | PARTIAL | watch:1050–1065 | 真实写入失败，缺来源索引、序号及非空原账恢复断言 |
| FIX11 | CLOSED | watch:1067–1081 | 真实重载、同版静音稿重发、无额外推送 |
| FIX12 | CLOSED | watch:1083–1118 | 有真实改期锚点、旧命令及回执输入 |
| FIX13 | PARTIAL | promises:1293–1332、1479–1517 | 纯 Gate 与引擎分别测试，缺真实 PromiseStore 重启和旧实例回流 |
| FIX14 | PARTIAL | promises:1519–1549 | 漏测 mappingData=nil 且实例有效、基线 false |
| FIX15 | CLOSED | promises:1551–1571 | 故障注入丢弃映射保存、重建引擎、重复十次、远端唯一 |
| FIX16 | CLOSED | promises:1573–1644 | 四个指定字段均有实际保护断言，未覆盖其他用户编辑字段 |
| FIX17 | PARTIAL | promises:1646–1675 | 回调关闭有断言，缺实际异步挂起、取消和协调器重入 |
| FIX18 | PARTIAL | promises:1677–1753 | 引擎错误注入有效，未证明真实设置重试入口及完整入账链路 |
| FIX19 | CLOSED | promises:1196–1233 | 第一轮列出的主要指定语义样例有实际断言 |
| FIX20 | PARTIAL | promises:1235–1272 | 有相关人及 599/601 秒，缺关键阈值等值和组合 |

**合计：12 项 CLOSED，8 项 PARTIAL。**

需要特别区分单个 FIX 的狭义关闭与原缺陷整体关闭。例如 FIX05 的三版本测试成立，但第四版本仍然存在来源链风险，因此 P1-05 不能整体关闭。

### 自测记录准确性

`docs/HANDOFF.md` §5.15 及本轮请求中的部分测试描述与实际源码存在差异。

| 记录描述 | 实际源码 |
|---|---|
| FIX14 指纹 3 项 | 实际为正常对照、映射损坏、缺实例 |
| FIX15 模拟崩溃 4 项 | 该编号下实际有 2 个 `check` |
| SnapshotApplyGate 9 项 | 当前对应区间可见 8 个 `check` |
| R-A01 真实修订入口 | Watch 中该编号验证同句保留，设计要求闲聊转明确承诺 |
| FIX20 长句与时间边界 | 第四项实际检查短语义键冲突 |

这些差异不足以否定开发方记录的整体测试通过数量，但需要修正覆盖范围说明。

---

# 六、P2 界面与统计逐项复验

## P2-01　手表空态

**结论：PARTIAL**

**位置**

- `Sources/Link/WatchLedger.swift:103–105`
- `Sources/UI/PromisesView.swift:42–59`
- `Sources/UI/WatchPolicy.swift:583–591`
- `Tests/watch/main.swift:285–292`

`hasMyDoneHistory` 已正确接入本人 done 历史。

但当前优先级仍然是：

```swift
if input.pendingCount > 0 { ... }
if input.hasHistory { return .allDone }
```

用户只要有一条历史完成记录，无本地积压但存在新落地录音等待转写时，可能直接进入 `.allDone`。

此外，`lastReceiptNewerThanTranscript` 只比较事件时间，没有按 segmentID 对应。

**期望**

最新录音的等待、部分转写及失败状态应得到准确表达。建议保留 segmentID 并按录音段关联回执和转写结果。

---

## P2-02　手机空态及复盘空态

**结论：CLOSED（第一轮基础要求）**

**位置**

- `Shared/Domain/PromiseDayEmptyStatePolicy.swift:17–56`
- `Phone/UI/PromiseHomeView.swift:530–558`
- `Phone/UI/ReviewView.swift:108–118`
- `Tests/promises/main.swift:1274–1288`

已根据真实录音状态区分等待、部分、完整无承诺、未录音及失败。

复盘空态已改为「本周暂无相关承诺原话。」

仍建议补充混合录音状态测试。当前完整录音和失败录音同时存在时，`.noPromiseFound` 优先于 `.transcriptFailed`。记忆范围限制也可能覆盖范围内实际存在的等待转写状态。

这些属于后续边界完善。

---

## P2-03　原话回听与不可用反馈

**结论：PARTIAL**

**位置**

- `Phone/UI/PromiseHomeView.swift:740–749、945–952`
- `Phone/UI/AudioLibraryView.swift:870–909`
- `Sources/UI/PromiseDetailView.swift:66`
- `Sources/UI/WatchCopy.swift:63`

手表引导及手机真实音频调用均已接入。

仍有三个具体问题。

### 原话没有定位到对应时间

手机当前调用：

```swift
audio.toggle(item.url)
```

没有使用 `utterance.offsetInSegment`。

点击录音第九分钟的一句原话，仍会从整段开头播放。现有 `AudioPlayback` 已提供 `seek`，可以直接支持定位。

### 播放失败可能静默

`AudioPlayback.toggle` 使用：

```swift
guard let created = try? AVAudioPlayer(contentsOf: url) else { return }
```

文件记录存在但文件损坏、不可解码时，界面没有收到失败反馈。

### 音频不存在时图标可能显示停止

界面直接比较两个可选 URL。两者均为 nil 时，相等判断成立，可能显示停止图标及「停止回听」无障碍标签。

**整改建议**

按原话偏移播放，返回明确的播放结果，并通过非空 URL 判断当前播放状态。

---

## P2-04　手机危险确认及同步反馈

**结论：PARTIAL**

**位置**

- `PromiseHomeView.swift:168–179、718–735、975–998`
- `PromiseStore.swift:159–189、243–274`

已确认：

- 有危险移除确认框。
- 有取消按钮。
- 有「正在同步」状态。
- 有超时重试提示。
- 首页实际展示 `syncNote`。

剩余问题主要来自跨端结果处理。

- 目标不存在但回执匹配时，pending 已清除，却没有明确的操作失败提示。
- 手表只读或拒绝操作且状态未变化时，手机可能提示「这条承诺已处理」，实际依然 active。
- `WatchLedger.applyExternal` 忽略 `perform` 的 `.saveFailed` 返回值，保存失败没有立即明确回执。
- 并发命令的单回执覆盖风险仍存在。

建议增加明确执行结果字段，区分成功、过期、已处理、只读、保存失败和目标不存在。

---

## P2-05　长期记忆、原话数量及日期口径

**结论：PARTIAL**

**位置**

- `PromiseStore.swift:203–212`
- `SettingsView.swift:265、450–458、498–500`
- `PromiseHomeView.swift:565、905–909`
- `CommitmentLedger.swift:291–295`

长期记忆有效数量、历史归档分开、复盘有效范围及 leftover 日期边界已改善。

### 剩余问题：手机卡片仍直接统计 revisions

`PromiseHomeView.swift:909` 仍然存在：

```swift
Text("\(commitment.revisions.count) 句原话")
```

一条原话创建承诺，用户随后完成，实际只有一句原话，但 revisions 有两条。

恢复时复用相同 `utteranceID`，`CommitmentLedger.utterances(for:)` 也可能返回重复原话。

此外，`.supported` 只建立手表本地索引，没有进入 commitment revisions。相关支持原话不会进入手机 `validUtterances` 或对应承诺回听列表。

**整改建议**

统一使用有效且去重后的原话 ID 集合，明确支持证据是否需要展示，并保证首页、长期记忆、复盘及详情按一致口径统计。

---

# 七、截图证据审查

已直接查看本轮指定的六张截图。

| 截图 | 可确认内容 | 结论 |
|---|---|---|
| `athos-phone.png` | 「还没有记录」、自动记录说明、正在连接手表 | 符合基础布局 |
| `athos-phone-seed.png` | 演示数据、还没完成、历史进行中事项 | 符合 |
| `athos-phone-prevday.png` | 12 月 16 日、2 段录音、1 条承诺、「给运营发个版本」、进行中、已改期 | 符合 |
| `athos-phone-settings.png` | 长期记忆「7 条有效」、自动同步开关关闭、v2.4.0 | 符合截图场景 |
| `athos-watch-promises.png` | 接下来、完成按钮、改期信息，无审批分区 | 符合 |
| `athos-watch-promiseDetail.png` | 承诺详情、截止时间、改期次数和原话 | 首屏符合 |

截图支持主要产品入口已经完成，但尚未提供以下可视证据：

- 手表详情滚动后的 iPhone 回听引导和移除确认。
- 手机展开卡片后的播放、停止及音频失败。
- 手机危险确认框及取消行为。
- 等待转写、部分转写、全部完成和转写失败。
- 手机操作拒绝、超时、保存失败。
- 提醒事项权限拒绝、系统设置、真实重试及用户修改保护。
- 历史待确认数据混入后的归档详情。

截图可以支持布局验收，无法单独证明对应操作链路。

---

# 八、建议 Round 3 新增强制回归

建议保留现有 FIX01–FIX20，并新增以下用例。

| ID | 场景 | 必须断言 |
|---|---|---|
| FIX21 | 同时间完整无关稿、局部空白覆盖 | 原承诺保留，零外部误删除 |
| FIX22 | A/B 同时支持，A 修改日期 | B 的有效支持不被失效 |
| FIX23 | A/B 交替否定、恢复、再次否定 | 每版有效证据和最终状态正确 |
| FIX24 | 陈述→问句→陈述→否定 | 原 UUID 连续可对账 |
| FIX25 | 连续两次日期纠正 | 原 UUID 保留，精确日期正确，真实改期次数为零 |
| FIX26 | 真实改期被推翻及后来又有独立改期 | 安全恢复、后续保护、统计一致 |
| FIX27 | 已完成原句扩写出新的独立事项 | 旧事项不恢复，新增事项正常创建 |
| FIX28 | mappingData=nil、needsBaseline=false、有效 ledgerID | 历史零创建 |
| FIX29 | 用户只修改优先级、列表、重复规则、地点 | 不自动删除或覆盖 |
| FIX30 | 手机进程重启后重发同序号快照 | 正确恢复全部业务账本 |
| FIX31 | 低序号快照携带匹配 commandID | 可处理回执，业务和游标不回退 |
| FIX32 | A/100→B/1→A/99 | 旧实例不能重新覆盖当前实例 |
| FIX33 | 新版含 `.dueCorrected` 的快照交给旧版模型 | 整份快照正常解码 |
| FIX34 | 日期纠正但录音时间未改变 | 旧详情锚点和旧手机命令均被拒绝 |
| FIX35 | 多条手机指令连续提交、快照合并 | 每条指令准确结束，零错误超时 |
| FIX36 | marker 查询挂起→关闭→开启→新任务 | 无过期写入、无重复创建 |
| FIX37 | 查询期间切换账本或目标被移除 | 旧轮次停止写入 |
| FIX38 | 0.60、0.15、600 秒、0.5 秒临界组合 | 等值及临界两侧行为符合设计 |
| FIX39 | 非空账本修订写盘失败 | 账本、索引、版本、序号、已处理集合完全一致，零推送 |
| FIX40 | 旧包装账本、真实人工确认历史、备份失败 | 兼容读取、历史保护及只读状态正确 |

---

# 九、未验证项及最终交付意见

## 9.1 未验证项

受本轮只读授权范围限制，以下项目保留为未验证：

- 开发方提供的 291、202、73、14 项实际运行结果及双端构建。
- 真实 EventKit 授权、列表变化、外部编辑、删除及 identifier 行为。
- 真实 WatchConnectivity 乱序、应用上下文合并、重新配对及多指令回执。
- 手机冷启动和手表旧账本迁移的设备运行结果。
- 手表详情滚动、危险确认和手机音频定位。
- 大字号、AOD、无障碍和真实长录音识别准确率。

本轮 REJECTED 有明确的源码逻辑依据，不依赖上述真机验证才能成立。

## 9.2 建议整改优先级

1. **先修手机游标、账本初始化及旧协议兼容。** 防止重启空账本、状态回退及整个快照无法解码。
2. **修提醒事项安全保护。** 解决映射单独丢失、用户编辑删除保护、任务代次及旧快照写入。
3. **重构修订来源链。** 统一支持、纠正、恢复、撤销和人工覆盖的优先级，保留每轮有效证据。
4. **补齐语义及同源保护。** 解决普通陈述误记、整句误挡、其他人主体继承和改期内容混淆。
5. **补齐真实链路回归及界面证据。** 优先验证上述 P0 路径，再复核全部 FIX。

---

## 最终结论

**Round 2：REJECTED（需整改）。**

本轮值得保留的改进包括真实账本事务测试、独立支持索引、日期纠正独立建模、提醒同步引擎拆分、旧规则入口拦截及双端基础界面调整。

当前最关键的问题集中在**修订证据生命周期、手机快照恢复与顺序保护、外部提醒数据安全、混合版本兼容性**。

在这些阻断项关闭之前，不建议将当前工作区认定为已完成验收，也不建议进入发布流程。

**本次审查未对工作区做任何修改。**
