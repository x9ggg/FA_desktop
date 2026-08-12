# FA_desktop 二期方案

**本文取代 [`DEV.md`](DEV.md) §十「二期待办的技术切入点」。** §十 是在校准/回放体系建立**之前**写下的构想,其中两项与现有 ADR 冲突,已在本文中砍掉并记录理由。

产品约束与领域术语见 [`../CONTEXT.md`](../CONTEXT.md) 与 [`adr/`](adr/);代码结构与不变量见 [`DEV.md`](DEV.md)。

---

## 一、目标

一期建成了完整的度量能力(Forecast Evaluation、Plan Replay、Calibration Cohort、不可变 trace),但**回放胜率没有聚合视图**——单次回放结果可见,"照它说的做长期能不能赚"不可见。

二期的目标是两件事,且第二件依赖第一件:

1. **让"模型准不准"可度量、可展示**
2. **把它作为开源发布的核心差异化**——市面上的 AI 分析工具没有一个展示自己的历史命中率,而本项目从 ADR-0003 起就把"不用未校准的数字冒充胜率"写进了地基

---

## 二、范围

### 做

| # | 项目 | 规模 |
|---|---|---|
| 0 | 回放胜率聚合器 | ~1 天 |
| 1 | 本地通知推送 | 小 |
| 1 | CI(GitHub Actions) | 小 |
| 1 | 换 GPL-3.0 | 十分钟 |
| 2 | 演示模式 fixture | 依赖样本积累 |
| 3 | 演示模式 + 社区文书 | 中 |

### 砍掉(**理由必须保留,防止被重新加回来**)

| 项目 | 砍掉理由 |
|---|---|
| **增量分析** | ① 只在 DeepSeek 上有收益——`supportsKvPrefixChain` 在能力矩阵里唯一为真,其余 7 家走独立模式,增量要携带上轮 user 原文,**反而更贵**;开源后用户用哪家不可控。② seq 重编号正面撞 [`DEV.md`](DEV.md) 不变量 1:上轮 K1 本轮变 K5,模型引用整体平移,属于"不会崩、只会静默算错"那一类。③ 它解决的是「贵」,不是本期要解决的「准不准」。<br>`Settings.incrementalMaxNewBars` 与 `_INCREMENTAL_OUTPUT_HARD_RULES.txt` 保持原状,`GeneralSettingsView.swift:71` 的「(本版尚未启用)」继续挂着。 |
| **经验库注入** | `PromptBundleIdentity.currentHash`(`RunRelationships.swift:111`)是对全部提示词字节做 SHA-256,注释明写 *"A prompt edit therefore creates a new Strategy Version cohort automatically"*,该 hash 进 `StrategyVersion` 并按 ADR-0018 分割校准队列。于是:**纳入 hash → 经验库每长大一次校准队列重置,n 归零;不纳入(DEV.md §十 原方案正是把 `experience/` 放在 `Resources` 外)→ prompt 组成变了而队列 key 未变,静默混池,直接违反 ADR-0018。** 两条路都摧毁第 0 项刚建立的度量能力。<br>若日后仍想要"经验积累",应做成**只给人看、不进 prompt** 的形态(如历史相似形态回顾面板),完全不碰 `StrategyVersion`。 |
| **决策树路径动画** | 四项里唯一零用户价值:不解决准不准(第 0 项)、不解决展示(演示模式)、不解决时机(推送)。且会给 577 行的 `DecisionGraphView.swift` 增加永久维护负担。 |

---

## 三、冻结纪律(本计划最容易破功的一条)

`StrategyVersion` 的身份是六元组(`RunRelationships.swift:58`):

```
modelID | baseURL | decisionStance | promptBundleHash | materialRulesVersion | replayPolicyVersion
```

其中 `promptBundleHash` 来自 `PromptBundleIdentity.composedHash`,除全部提示词字节外,还包含三个运行时开关:

- `prompt.stage1InjectPatternBriefs`
- `prompt.stage2LoadFullStrategyLibrary`
- `general.enableNextBarPrediction`

按 ADR-0018,不同 `StrategyVersion` 不得混池。因此在样本积累窗口内:

> **改动任何一个提示词文件、更换模型、更改 stance、翻动上述三个开关中的任何一个 → 校准队列重置,n 归零重来。**

**操作纪律**:在阶段 0 开始之前,把提示词与设置改到发布形态,然后冻结;阶段 1 的推送/CI/换许可证都不碰 prompt,可安全并行。

若中途确实需要改提示词,**接受重新计时**,不要试图绕过 cohort 分割。

---

## 四、执行顺序

顺序不是偏好,是**日历时间依赖**:演示模式的 fixture 要有说服力,必须包含多轮**已回放完成**的记录;而回放完成需要等 K 线真的走完、TP1 或止损真的触发(`ReplayPolicyVersion.v1` 持有期上限 **20 根收盘棒**),这是日历时间,加班无法压缩。`lowSampleWarningThreshold = 20`,所以目标是 **n ≥ 20**。

```
阶段 -1   提示词 / 模型 / stance / 三开关 → 改到发布形态,冻结
             ↓
阶段 0    回放胜率聚合器
             ↓
阶段 1    开始积累样本 ─────────────────────────┐
          并行:本地通知推送 · CI · 换 GPL-3.0   │  全程不碰 prompt
             ↓                                   │
阶段 2    n ≥ 20 后制作 fixture ←────────────────┘
             ↓
阶段 3    演示模式 → CONTRIBUTING / SECURITY / issue template → 开源发布
```

**反向排法是陷阱**:先做演示模式,只能得到一份没有回放结果的空壳 fixture,或者伪造数字——后者会摧毁本期全部意义。

---

## 五、各项定稿

### 阶段 0 · 回放胜率聚合器

**底层已就绪,不要重复造**:

| 已有 | 位置 |
|---|---|
| `ReplayCoverage` / `ReplayCoverageSample` | `AI/PlanReplayEngine.swift:234-285` |
| `ReplayCoverage.aggregate(_:)`,ADR-0014「歧义留在分母」已实现于 `coverageRatio` | 同上,已被 `PlanReplayEngineTests.swift:618` 覆盖 |
| 每个 `PlanReplayOutcome` 自带 `coverageSample` | 5 处构造点 |
| Wilson 95% 置信区间 + 低样本警告 | `AI/ForecastEvaluation.swift:582`,`lowSampleWarningThreshold = 20` |
| 逐条回放结果与终态判定 | `Records/AnalysisEvidenceLedger.swift:26,34` |

**要做的**:

1. 新增按 `StrategyVersion` 分队列的**胜率聚合**,对标现有 `ForecastAccuracyAggregator`,**复用** `ForecastEvaluation.swift:582` 的 Wilson helper,不要重写
2. 对同一批 entries 调用现成的 `ReplayCoverage.aggregate`
3. `AnalysisEvidenceView`(`Records/AnalysisEvidenceCoordinator.swift:29`)增加 `replayWinRateReport` / `replaySampleCount`
4. `Views/Sidebar/EvaluationPanelView.swift` 增加一个区块,与现有 `metricCard` / `pendingLine` 风格一致

**验收标准(5 条测试)**:

| # | 规则 | 断言 |
|---|---|---|
| 1 | ADR-0018 | 两个不同 `StrategyVersion` 的回放不进同一个聚合 |
| 2 | ADR-0014 | 路径歧义不计入胜负,但计入 coverage 分母 |
| 3 | ADR-0016 | `timedOut` 不打盈亏标签,单独计数 |
| 4 | ADR-0059 | 输出同时含 百分比 + n + Wilson CI + coverage + 低样本警告 |
| 5 | 边界 | n = 1 不崩,CI 区间合理 |

**ADR-0059 明确禁止在低样本时隐藏百分比**(字段注释:*"never suppresses the percentage"*)。诚实的做法是把不确定性摆出来(`67% [9%, 99%]`),不是把数字藏起来。

### 阶段 1 · 本地通知推送

- macOS `UNUserNotificationCenter`,**默认开启**。本地通知不出机器:零配置、零数据外发、零凭据、零第三方依赖
- 挂在 `WorkbenchViewModel` 的分析完成扇出里,与提示音同级
- 走 `ImmediateOpportunityNotice` 语义(`AI/ReferencePlanContract.swift:112`),**不携带具体价位**
  - 理由是语义而非安全:该类型的定义本身就是"当前价格必须由交易者重新核对",通知里放一个已过时的价位自相矛盾。ADR-0001 把交易决策留给用户,主动推送必须停在"该去看一眼",不能滑向"该下单了"
- **同时修正 [`DEV.md`](DEV.md) §十 中的「有下单机会」**——`CONTEXT.md` 词汇表已把该词列入 Reference Trading Plan 的 _Avoid_ 清单,文档里留着禁用词会误导后来的人与 agent

原计划的飞书 / PushPlus 第三方渠道已砍掉,随之作废的还有"webhook 存入钥匙串"方案(无凭据可存)。

### 阶段 1 · CI

GitHub Actions,**串行**执行:

```
swift build  →  swift test  →  swift run FinanceAgent --selftest
```

三者全绿才准合并。

- `--selftest` **必须进 CI**:那 23 项自检保护的是 9 条"错了不会崩、只会静默算错"的不变量,而它们**不在 XCTest 里**,只跑 `swift test` 会漏掉整条不变量防线
- **必须串行**:SwiftPM 的 `.build` 有构建锁,并行构建会导致 `DerivedSources/resource_bundle_accessor.swift` 丢失并报 "missing inputs"(见 [`DEV.md`](DEV.md) §一)。不要为提速开 matrix 并行跑同一个 `.build`,否则会得到间歇性红的 CI,新贡献者第一次提 PR 就会撞上
- **不引 lint**:零第三方依赖是硬约束

### 阶段 1 · 换 GPL-3.0

> **本段刻意保留 “AGPL-3.0” 字样,请勿清理。** 这是决策记录,必须能指名换掉的是什么;
> 若把它抹成“此前的许可证”,未来读者无法还原这个决定。清除 AGPL 声明的要求只针对
> **许可证文件与用户可见文档**,不适用于历史记录。

原先的 AGPL-3.0 其核心是网络服务条款(第 13 节),对一个纯本地 macOS 桌面应用基本失效——没有人会“通过网络提供”它。也就是说付出了强传染性劝退贡献者的代价,却拿不到它的好处。趁仓库只有 1 个 commit、0 个外部贡献者时更换为 GPL-3.0:有了贡献者之后,更换许可证需要每一位贡献者同意。

三处引用(已完成):

- `LICENSE`
- `README.md` 的许可证声明
- `Scripts/build_app.sh` 的 `NSHumanReadableCopyright`

### 阶段 2–3 · 演示模式

- 内置 fixture **+** 允许回放用户自己的记录
- fixture 必须来自冻结后的同一 `StrategyVersion`,经 `Records/PendingWriter` 脱敏管线处理
- 显著标注「示例数据」
- 选材用久远历史行情,避免被读作对当前市场的投资建议

### 数据源默认值

开源发布时**默认只启用 Binance**(唯一 Official 信任层级,公开 K 线免 Key、有官方文档)。

东财 / 腾讯 / 新浪 / TradingView 兼容源**保留代码但默认关闭**,由用户显式启用,沿用现有 `ProviderTrustTier` 三级可见分类与候选卡片的已知限制提示。

理由:`Data/TradingViewClient.swift:222-226` 通过设置 `Origin` 与 `User-Agent` 头绕过服务端来源校验(代码注释:"必须带 Origin,否则握手返回 HTTP 400"),另三家为无文档私有接口。自用是灰色地带,**公开发布即公开传播规避手段**。把"要不要用"连同风险一起交给用户,与 ADR-0001「把决策留给用户」同源。

实现方式为**运行时默认关闭**,不用编译期 flag(会让 CI 与测试矩阵翻倍,且 `ProviderAdapterContractTests` 需要这些源在场),也不拆独立仓库(`MarketDataSource` 是内部协议,没有稳定插件 ABI)。

### 开源受众

- **中文优先**。29 个中文提示词是核心资产,且与表格列名/列宽/小数位强绑定([`DEV.md`](DEV.md) §五 警告改一边会让模型读错列),翻译等于重做核心并冒破坏不变量的风险
- 补一份**英文 README 摘要**
- issue template 自动打 `needs-triage`,与 [`agents/triage-labels.md`](agents/triage-labels.md) 对齐

---

## 六、待定

- **演示模式的入口位置**:现有 7 个侧边栏页签,是加第 8 个、放菜单、还是独立窗口——留到阶段 3 对着实际界面决定
