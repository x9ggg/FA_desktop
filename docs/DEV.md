# FA_desktop 开发文档

面向要读代码、改代码、做二次开发的人。产品怎么用、界面每个控件什么意思、术语解释，见
[`../README.md`](../README.md)；领域术语、业务约束与架构决策见
[`../CONTEXT.md`](../CONTEXT.md) 和 [`adr/`](adr/)；二期范围与提示词冻结纪律见
[`PHASE2.md`](PHASE2.md)。

---

## 一、开发环境与常用命令

| 项目 | 要求 |
|---|---|
| 系统 | macOS 14 (Sonoma) 或更高 |
| 工具链 | Swift 6+（Xcode Command Line Tools 即可，**不需要完整 Xcode**） |
| 依赖 | **零第三方依赖**，纯 SwiftPM + 系统框架（SwiftUI / AppKit / Foundation / Security） |
| 语言模式 | Swift 6 工具链跑 `.v5` 语言模式（`Package.swift` 中 `swiftLanguageMode(.v5)`） |

```bash
swift build                          # 调试构建
swift run FinanceAgent               # 直接启动（开发迭代最快）
swift run FinanceAgent --selftest    # 23 项核心逻辑自检，不联网，秒级返回
./Scripts/build_app.sh release       # release 构建 → 组装 .app → ad-hoc 签名 → dist/
```

几个容易踩的点：

- **正式测试与离线自检分工不同**。`swift test` 运行 `Tests/FinanceAgentTests/` 中的 XCTest；
  `Util/SelfTest.swift` + `--selftest` 提供不联网的快速核心逻辑自检。新增 XCTest 用例直接放入对应测试文件，
  需要覆盖启动路径时再补充 `runSelfTests()` 登记。
- **不要在并发/后台任务里跑 `swift build`**。SwiftPM 的 `.build` 有构建锁，并行构建会导致
  `DerivedSources/resource_bundle_accessor.swift` 丢失、报 "missing inputs"；修复办法是
  `touch Package.swift` 触发重新 planning。
- 打包脚本是手写 bundle（不依赖 `xcodebuild`）：复制可执行文件 + SwiftPM 资源 bundle，
  写 `Info.plist`，最后 `codesign --sign -` 做 ad-hoc 签名。改 bundle ID / 版本号就改这个脚本。

---

## 二、架构分层与数据流

```
        ┌─────────────── Views (SwiftUI) ───────────────┐
        │  ContentView / ControlBar / Chart / Sidebar   │
        └───────────────────▲───────────┬───────────────┘
                   @Published│           │用户操作
        ┌───────────────────┴───────────▼───────────────┐
        │        ViewModels（@MainActor 编排中枢）        │
        │  WorkbenchViewModel / StreamVM / Presentation │
        └──────┬───────────────────────────────┬────────┘
               │ MarketDataSource 协议          │ StreamCallbacks / OrchestratorEvent
        ┌──────▼──────────┐            ┌───────▼────────────────┐
        │  Data（actor）   │            │  AI（编排 + 客户端）     │
        │  TV WS 协议      │            │  Prompt / LLM / 校验    │
        │  刷新循环/快照   │            │  两阶段编排 / 追问      │
        │  指标/收盘判定   │            └───────┬────────────────┘
        └─────────────────┘                    │
                                        ┌──────▼──────┐
                                        │   Records    │ 落盘（脱敏）
                                        └─────────────┘
```

**两条主要数据流**（时序上互斥：分析期间图表冻结）：

```
实时流（每 refresh_interval_ms 一次）
  RefreshLoop.start() → AsyncStream<RefreshEvent>
    → source.latestSnapshot(n + 50 + 5)      // 指标预热余量
    → 建 WebSocket、拉取、解析、断连
    → yield .frame([KlineBar])               // newest-first 原始棒
  ViewModel 收到 → buildLiveFrame(含未收盘棒) → currentFrame → ChartView 重绘

分析流（点"提交分析"一次）
  buildAnalysisFrame(仅已收盘棒, 重编号 seq=1..n, 全量算指标后截前 n 项)
    → 冻结图表（frozenFrame）
    → TwoStageOrchestrator.submit
        ├ checkPreflightData（§1.1 程序闸门）
        ├ 阶段一：system(逐字节稳定) + user(两张表 + 程序特征 + 预填充) → SSE 流式
        ├ Validator + Stage1Normalizer（程序覆写 direction、注入程序节点）
        ├ StrategyRouter：按 cycle_position + detected_patterns 选策略 txt
        ├ gate_result ∈ {wait, unknown} → 短路，程序合成"不下单"（省一半 token）
        ├ 阶段二：前缀链（DeepSeek）或独立模式 → SSE 流式
        ├ Validator + Stage2Normalizer（不下单不变量、跳动校正、预测守卫）
        └ PendingWriter.saveFull（脱敏后落盘）
    → AnalysisDisplay 解析 → 各面板展示 → FreeChatSession 可追问
```

---

## 三、跨层契约（改动时别破坏）

三个层之间只通过这几个类型交流，替换实现时对着它们改即可：

| 契约 | 位置 | 说明 |
|---|---|---|
| `MarketDataSource` | `Data/DataContracts.swift` | 数据源协议（**拉模型**）：`connect / subscribe / latestSnapshot(n) / unsubscribe / setExchange`。ViewModel 只依赖协议，换数据源不用动 UI |
| `RefreshEvent` | 同上 | `.frame([KlineBar])` / `.status(String)`，刷新循环的唯一出口 |
| `KlineBar` / `KlineFrame` | `Models/Kline.swift` | 全项目唯一的 K 线表示；`IndicatorBundle` 与 bars 等长同序 |
| `OrchestratorEvent` | `AI/AIContracts.swift` | 阶段开始/重试/失败/完成、闸门不足、记录已存、已取消 |
| `StreamCallbacks` | 同上 | 事件 + 思考流 + 正文流 + 轮次记录 + usage 五个回调 |
| `AnalysisOutcome` | 同上 | `stage1` / `stage2`（动态 `JSONValue`）+ 策略文件 + usage + 错误 |
| `AnalysisDisplay` | `ViewModels/AnalysisPresentation.swift` | JSON → 界面展示模型的唯一解析点。**模型 JSON 字段名如有变更，只改这里** |
| `ProviderProfile` | `AI/ProviderProfile.swift` | 服务商能力矩阵：思考参数形式、是否支持思考强度、max tokens 字段名与上限、能否走前缀链缓存 |

---

## 四、必须遵守的业务不变量

这些不是代码风格，是错了就出错误结论的硬约束。自检里有对应用例保护，改动前请先读 `Util/SelfTest.swift`。

1. **数组一律 newest-first**：`bars[0]` 最新。`seq=1` 是最新**已收盘**棒，`seq=0` 是未收盘棒。
   几乎所有特征计算都依赖这个方向，反了不会崩，只会静默算错。
2. **AI 只看已收盘棒**：分析帧丢弃未收盘棒；未收盘棒只进实时图表帧（空心虚线绘制）。
   图表冻结时隐藏未收盘棒，保证界面 `#1` 与模型口中的 `K1` 是同一根。
3. **指标预热**：每次抓 `n + 50 + 5` 根，EMA20/ATR14 在全量上算完后**截取前 n 项**，
   否则 K1 处会是 NaN。`indicatorWarmupBars = 50` 定义在 `Data/DataContracts.swift`。
4. **时间按 UTC 墙钟渲染，不做本地时区换算**（保持数据身份稳定）。`Util/TimeFormat.swift`
   里的 formatter 固定 `TimeZone(identifier: "UTC")` —— 这是刻意的，不是 bug。
5. **两阶段 system prompt 逐字节相同**。这是 DeepSeek KV 前缀缓存生效的前提，破坏它 prompt 成本翻数倍。
   凡是参与 system 拼接的内容都不能含时间戳、随机数、字典序不稳定的序列化。
6. **绝不发送采样参数**：`temperature` / `top_p` / `presence_penalty` / `frequency_penalty`
   与思考模式不兼容，`LLMClient` 里任何情况都不带这些字段。
7. **落盘与日志前递归脱敏 API Key**（`Util/MaskSecret` + `Records/PendingWriter`）。
8. **"不下单"不变量**：`order_type == "不下单"` 时四价、方向、预估胜率必须全为 `null`。
   schema 校验、`Stage2Normalizer` 强制归零、界面门槛压制三层兜底。
9. **收盘倒计时用取模算法**：`remainder = (now - ts_open) % duration`，抗数据源固定时区偏移；
   月线（`1M`）走日历月判定，不能落进分钟正则。

---

## 五、常见改动怎么做（扩展点）

**加一个模型服务商**
1. `AI/ProviderProfile.swift`：`ProviderKind` 加 case，补 `displayName / defaultBaseURL /
   defaultModel / suggestedModels / defaultContextWindow`，在 `detect` 里加 Base URL 与模型名识别，
   在 `make(kind:model:)` 里给出能力矩阵（思考方言、effort 支持、max tokens 字段与上限、前缀链）。
2. 若思考参数是新形态，`ThinkingStyle` 加 case，并在 `AI/LLMClient.swift` 的 `thinkingFields` 里实现。
3. `Util/SelfTest.swift` 补一条识别 + 请求体断言。设置界面无需改动（下拉自动枚举全部 case）。

**加一个数据源**
实现 `MarketDataSource` 协议即可，ViewModel 与 UI 不用动。注意保持 newest-first、
`seq` 编号、毫秒时间戳，以及"只对最新一根判是否未收盘"这三条语义。

**改发给模型的表格格式**
`AI/KlineTableRenderer.swift`（K 线表）与 `AI/KlineFeatures.swift`（几何特征表）。
**改之前想清楚**：`Resources/prompts/` 与 `prompts_internal/` 里的规则文本与列名、列宽、
小数位是绑定的，只改一边会让模型读错列。

**加一个侧边栏页**
`ViewModels/WorkbenchViewModel.swift` 的 `SidebarTab` 加 case（`Int` rawValue，注意顺序即显示顺序），
在 `Views/Sidebar/SidebarTabsView.swift` 的 switch 里渲染。程序化切页用 case 名，不要依赖 rawValue 数值。

---

## 六、模块地图与各文件职责

约 11000 行 Swift，分层如下（`Sources/FinanceAgent/`）：

### App/（1 文件）— 入口
`FinanceAgentApp.swift`：`@main` 入口与窗口场景；解析 `--selftest` 参数。

### Models/（2 文件，275 行）— 共享数据模型
| 文件 | 职责 |
|---|---|
| `Kline.swift` | `KlineBar`（seq/ts/OHLC/volume/closed）、`IndicatorBundle`、`KlineFrame`、错误类型。**全局约定：数组 newest-first，`bars[0]` 最新；`seq=1` 最新已收盘，`seq=0` 未收盘** |
| `Settings.swift` | 全部配置项模型、`SettingsStore`（读写 + 钥匙串）、`AppPaths`（数据目录解析与目录初始化） |

### Data/（9 文件，1365 行）— 行情数据
| 文件 | 职责 |
|---|---|
| `TradingViewClient.swift` | **自实现 TradingView WebSocket 协议**：`~m~<长度>~m~<JSON>` 帧编解码、心跳回显、`set_auth_token → chart_create_session → resolve_symbol → create_series` 握手流程、10 秒硬超时、单次拉取后立即断连（规避匿名限流） |
| `TradingViewSource.swift` | 数据源门面（actor）：周期↔协议 resolution 映射、交易所自动探测、结果转 `KlineBar`、仅对最新一根判定是否未收盘、失败时给出可操作的中文文案 |
| `MarketDefaults.swift` | 交易所预设与探测顺序、A 股 SSE/SZSE 推断（含 688/689 只能 SSE）、港股代码规则、加密交易所、已知指数表、黄金换码（TVC/CAPITALCOM 上代码是 `GOLD`） |
| `SymbolLookup.swift` | 中文/英文名称 → 交易所+代码 别名表（内置 52 条，可用 `config/tv_symbol_aliases.json` 扩展） |
| `RefreshLoop.swift` | 定频刷新循环：固定频率补偿、防重叠、失败指数退避（0.5→10 秒）、事件流输出 |
| `Snapshot.swift` | 两种快照：`buildAnalysisFrame`（仅已收盘，给 AI）/ `buildLiveFrame`（含未收盘，给图表） |
| `Indicators.swift` | EMA（简单均值播种 + α=2/(p+1) 递推）、ATR（Wilder 平滑），预热期为 NaN |
| `BarCloseWait.swift` | 收盘倒计时**取模算法**（抗数据源固定时区偏移）、月线用日历月判定 |
| `DataContracts.swift` | `MarketDataSource` 协议与事件类型（UI 只依赖协议，便于替换数据源） |

### AI/（17 文件，3908 行）— 分析编排
| 文件 | 职责 |
|---|---|
| `TwoStageOrchestrator.swift` | 两阶段主流程：前置数据闸门 → 阶段一 → 校验重试 → 策略路由 → 闸门短路判断 → 阶段二 → 校验重试 → 落盘，全程发事件与流式回调 |
| `PromptAssembler.swift` | 消息组装。两阶段共享**逐字节相同**的 system prompt（KV 前缀缓存关键）；DeepSeek 走前缀链模式，其他 provider 走独立模式 |
| `PromptLibrary.swift` | 加载 `Resources/prompts`（策略知识库）与 `prompts_internal`（输出契约），带缓存 |
| `LLMClient.swift` | OpenAI 兼容 SSE 流式客户端：思考流/正文流分离、usage 与缓存命中统计、按服务商适配 thinking 方言、400 时自动去掉不被接受的参数重试、**绝不发送 temperature 等采样参数**（与思考模式冲突） |
| `ProviderProfile.swift` | 服务商能力矩阵：识别厂商（按 Base URL 优先、模型名兜底）并给出思考参数形式、是否支持思考强度、max tokens 字段名与上限、是否可用前缀链缓存 |
| `KlineTableRenderer.swift` | K 线数值表渲染（列名列宽稳定，这是发给模型的"契约"） |
| `KlineFeatures.swift` | 单棒几何 16 字段：棒型分类（inside→outside→doji→trend→other 优先级）、实体/影线比、收盘位置、Range÷ATR、EMA 关系、重叠度、ii/iii、ioi、微双、缺口、后续跟随 |
| `MarketFeatures.swift` | 40 棒结构特征：区间位置分区、铁丝网评分、波段枢轴与结构（HH+HL / LL+LH）、突破·收回·回测事件、H/L 计数、支撑阻力候选、Measured Move 目标 |
| `StrategyRouter.swift` | 按周期位置与形态标签路由策略文件；剔除反向文件并追加 4 个常驻文件 |
| `PatternRouting.swift` | 形态标签合并（模型输出 + 入场类型映射 + 周期映射 + 关键词匹配），铁丝网标签受程序评分门控 |
| `DecisionNodes.swift` | 程序确定性节点：前置数据充足性、方向五信号投票（**覆写模型给的方向**）、Always-In 判定、程序预填充提示块 |
| `DecisionTree.swift` | 解析决策树文本供界面展示；闸门短路时合成完整的"不下单"结论 |
| `Validator.swift` | 五类错误分类（语法/缺字段/值不符/无 JSON/额度耗尽）、JSON 修复管道（引号归一、去围栏、括号平衡）、重试反馈生成 |
| `Stage1Normalizer.swift` | 阶段一归一化：拆嵌套、注入程序节点、补策略文件、形态一致化、枚举别名、逐棒摘要补齐 |
| `Stage2Normalizer.swift` | 阶段二归一化与守卫：**不下单不变量**、突破单跳动校正、终点与结论一致性、概率归一、**预测方向守卫**、理由 280 字截断 |
| `FreeChatSession.swift` | 追问会话：稳定前缀（含程序合成的 K1 客观事实，避免模型复用自己上轮的幻觉）、流式回复、追问落盘 |
| `TokenLedger.swift` | 上下文用量账本，80% / 95% 告警 |
| `AIContracts.swift` | 事件、回调、结果、取消令牌等对外契约 |

### ViewModels/（3 文件，1359 行）— 状态编排
| 文件 | 职责 |
|---|---|
| `WorkbenchViewModel.swift` | 全局编排中枢：连接/订阅/刷新循环、等待收盘倒计时与自动提交、分析启动与完成的成套副作用（冻结图表、清面板、切页、提示音）、持续跟踪、追问 |
| `AnalysisPresentation.swift` | 把模型返回的动态 JSON 解析为界面展示模型（含置信度门槛压制、盈亏比计算、支撑阻力取档） |
| `StreamViewModel.swift` | 思考/正文流式文本缓冲与分段标题、字数统计、追问输入态 |

### Views/（17 文件，2919 行）— 界面
`ContentView`（总布局）、`ControlBarView`、`FlowBarView`、`SummaryStripView`、
`Chart/ChartView` + `ChartGeometry`（Canvas 绘制与坐标映射）、`Sidebar/` 六个页面（含 `DecisionGraphView` 决策树流程图）、
`Settings/` 两个设置页、`Components/`（`MonoTextView` 大文本视图、`SymbolPickerPopover` 品种选择器）。

### 其他
- `Records/PendingWriter.swift`：分析记录与追问落盘，**写入前递归脱敏 API Key**，磁盘错误不影响主流程
- `Theme/Theme.swift`：统一颜色与字体（硬编码色值已收敛为单一来源）
- `Util/`：`JSONValue`（动态 JSON）、`Keychain`（凭据安全存取与兼容读取）、`TimeFormat`（时间按 UTC 墙钟渲染）、`SelfTest`（23 项自检）
- `Resources/prompts/`（29 个）：价格行为策略知识库，**作为稳定提示词资产保存**
- `Resources/prompts_internal/`（22 个）：输出契约、术语表、交易倾向指导等运行时提示词资源
- `Scripts/build_app.sh`：构建 → 组装 `.app` → ad-hoc 签名

---



## 七、服务商能力矩阵（实现视角）

`ProviderProfile.detect(_:)` 先按 Base URL 判定，模型名兜底；`make(kind:model:)` 给出这张表。
请求体组装、`supportsKvPrefixChain` 判定、设置界面的置灰与摘要行，全部以它为唯一来源。

| kind | 思考方言（`ThinkingStyle`） | `reasoning_effort` | max tokens 字段 / 上限 | 前缀链缓存 |
|---|---|---|---|---|
| `deepseek` | `thinking.adaptive` + `output_config.effort` | 发 | `max_tokens` / 393216 | **是**（唯一） |
| `openai` | 不发 | 发（`max` → `high`） | `max_completion_tokens` / 128000·16384 | 否 |
| `grok` | 不发 | 仅模型名含 `mini` 才发 | `max_tokens` / 131072 | 否 |
| `kimi` | 不发 | 不发 | `max_tokens` / 32768 | 否 |
| `qwen` | 顶层 `enable_thinking` | 不发 | `max_tokens` / 16384 | 否 |
| `glm` | `thinking.type` | 不发 | `max_tokens` / 98304 | 否 |
| `claude` | 4.6+/5 用 `thinking.adaptive`；4.5 及更早用 `budget_tokens` | 发 | `max_tokens` / 128000（haiku 64000） | 否 |
| `generic` | 不发 | 发 | `max_tokens` / 524288 | 否 |

两点实现细节：

- **Claude 的方言按模型名分流**。`budget_tokens` 在 Opus 5 / Sonnet 5 / Opus 4.8 等模型上已移除，
  发了会 400；只有 4.5 及更早才用它。判定在 `make(kind:model:)` 里按 `-4-5` / `-4-1` / `-3-` 命中旧模型。
- **400 自动降级重试**：`LLMClient.degrade(_:body:)` 按 `stream_options` →
  `reasoning_effort` → `thinking`/`output_config` → max tokens 字段名互换 → 数值下调 的顺序，
  每步去掉一个不被接受的参数重试一次，最多 5 轮，并打印中文提示。加新服务商时通常不需要改它。

---

## 八、自检（`--selftest`）覆盖什么

`swift run FinanceAgent --selftest` 跑 `Util/SelfTest.swift` 里的 23 项，全部离线、秒级：

| 组 | 覆盖内容 |
|---|---|
| 指标 | EMA 种子（前 p 个简单均值）与 α 递推、ATR Wilder 平滑、预热期 NaN |
| 收盘判定 | 取模算法（含 elapsed 为负的时区偏移场景）、开盘瞬间边界、向上取整 |
| 快照语义 | 分析帧丢弃未收盘棒、K1 对齐、指标截取后 K1 非 NaN、数据不足返回 nil、实时帧保留 seq=0 |
| 品种解析 | 黄金按交易所换码（TVC 用 `GOLD`）、A 股 SSE/SZSE 推断、**含字母代码不得被当港股**（NAS100 回归）、`交易所:代码` 显式指定 |
| 策略路由 | 震荡区间加载两文件、`extreme_tr` 返回空（不交易） |
| 归一化 | 不下单不变量（四价与胜率全 null） |
| 安全 | API Key 脱敏后原文不可见 |
| 回归 | `AIUsage.add` 是累加语义（锁住"累计快照必须覆盖赋值"的约定） |
| 回归 | `formatPrice` 六位数不得变科学计数法；`StructureLevelUI.fmt` 往返解析不得被千分位污染 |
| 服务商 | 六家 Base URL 识别、max tokens 字段选择、grok-4 不发 effort、四种思考方言、仅 DeepSeek 走前缀链、400 降级顺序、Claude 方言按模型分流 |

新增用例：在 `CoreTests` 加方法 → 在文件末尾 `runSelfTests()` 里登记调用 → 更新末尾打印的通过条数。

---

## 九、性能特征与注意事项

按量级从大到小，改性能前先看这个排序，别把力气花在噪声上：

| 环节 | 频率 | 量级 | 说明 |
|---|---|---|---|
| TradingView WebSocket 往返 | 每 tick（默认 1s） | 数百毫秒 | **主导项**。单次拉取即断连（规避匿名限流），所以每 tick 都有完整握手开销 |
| LLM SSE 流式请求 | 每次分析 1~2 次 | 数十秒 | 阶段一 + 阶段二；闸门短路时只发一次 |
| Prompt 组装 | 每次分析一次 | 数十毫秒 | system 约 42KB + 策略文件 + 两张表；一次分析只做一次 |
| 特征计算 | 每次分析一次 | 毫秒级（n=100） | 16 字段单棒几何 + 40 棒结构特征 |
| 指标计算 | 每 tick | 微秒~毫秒 | EMA/ATR 都是 O(n) 单遍，n 通常 155 |
| Canvas 重绘 | 数据变化时 | 毫秒级 | 全量重画约 100~200 根蜡烛 + 叠加物 |

三个已经踩过的坑，改相关代码时注意别退回去：

- **大文本不要用 SwiftUI `Text`**。system/user prompt 动辄四五万字符，`Text` +
  `fixedSize(vertical:)` + `textSelection` 会在主线程做全量排版，直接卡死界面。
  "原始"页与流式窗格都改用了 `Views/Components/MonoTextView.swift`（`NSTextView` 封装，
  开启非连续布局，只排版可见区域）。
- **卡片不要在垂直方向"贪心"**。`SummaryStripView` 曾因卡片内放 `Spacer()` 抢走 VStack
  剩余空间，把图表挤到半屏；现在用固定高度。
- **流式文本必须增量追加，不能整体替换**。`MonoRichTextView` 用 Coordinator 记录每段已渲染的
  UTF-16 长度，`updateNSView` 只 `append` 新增尾部；只有 `generation`（reset 计数）或字号变化时
  才整体 `setAttributedString`。整体替换是 O(n²)，4 万字的流式会把主线程打爆，且每次都会清掉用户选区。

本轮加入的两条 UI 层约束：

- **状态栏只能通过 `setStatus` / `clearStatusError` / `reportFailure` 写**（`WorkbenchViewModel`）。
  直接赋值 `statusLine` 会绕过分级与抑制窗口，让每秒一次的刷新进度把失败原因刷掉。
  error 级在 60s 内不被 info 级覆盖；用户主动动作与"连败恢复"信号走 `clearStatusError` 显式降级。
- **分析帧命名一律用"已订阅目标"**（`subscribedSymbol ?? selectedSymbol`），不能用输入框即时值——
  用户边打字边刷新时，半截品种名会被写进帧、进而写进 prompt。

关于追问任务的一条并发约束：**`followupStreaming` 这个闸门只能由追问任务自己在结束时放开**
（`stream.endFollowup()` 在任务的成功/失败分支里调用）。`StreamViewModel.reset()` 与
`stopFollowup()` 都刻意不碰它 —— 提前放开会让用户在旧任务仍在飞时发起第二次 `send`，
两个 `send` 并发写同一个会话。`FreeChatSession` 也因此是 `actor` 而非 `class`。

---

## 十、二期方案

**完整方案见 [`PHASE2.md`](PHASE2.md)** —— 范围、执行顺序、各项验收标准与冻结纪律都在那里。

本节原先列的五项待办，是在校准 / 回放体系建立**之前**写下的构想，其中两项与现有 ADR 冲突，已在二期评审中重新裁定：

| 原待办 | 裁定 |
|---|---|
| 增量分析 | **砍掉**。只在 DeepSeek 上有收益（`supportsKvPrefixChain` 唯一为真），其余服务商要携带上轮 user 原文，反而更贵；`seq` 重编号会撞上不变量 1（newest-first），属"不会崩、只会静默算错"那一类 |
| 经验库注入 | **砍掉**。`PromptBundleIdentity` 对全部提示词字节做哈希并进入 `StrategyVersion`：注入经验库要么让 Calibration Cohort 反复重置（n 归零），要么静默混池违反 ADR-0018 —— 两条路都摧毁校准能力。若仍想要"经验积累"，应做成只给人看、不进 prompt 的形态 |
| 决策树路径动画 | **砍掉**。零用户价值，且会给 577 行的 `DecisionGraphView.swift` 增加永久维护负担 |
| 演示模式 | 保留。内置 fixture + 可回放自己的记录；fixture 需等样本积累到 n ≥ 20 才有说服力 |
| 飞书 / PushPlus 推送 | 改为 **macOS 本地通知**（`UNUserNotificationCenter`），默认开启。零外发、零配置、零凭据、零第三方依赖；挂在 `WorkbenchViewModel` 完成扇出里，与提示音同级。走 `ImmediateOpportunityNotice` 语义，**不携带具体价位** —— 该类型的定义本身就要求交易者重新核对当前价格 |
| （新增） | **第 0 项：Plan Replay 胜率聚合器**（`Preliminary Replay Win Rate`）。规格见 GitHub issue #1 |

⚠️ **改提示词之前先读 [`PHASE2.md`](PHASE2.md) §三**：样本积累窗口内改动任何提示词文件、模型、stance，或 `stage1InjectPatternBriefs` / `stage2LoadFullStrategyLibrary` / `enableNextBarPrediction` 三个开关，都会开启新的 Calibration Cohort 并把 n 归零。

---

## 十一、改动前的三条底线

1. **数组 newest-first**、**分析快照只含已收盘棒**、**两阶段 system prompt 逐字节相同**。
   前两条错了会静默算错，第三条错了 prompt 成本翻数倍。
2. **改完先跑 `swift run FinanceAgent --selftest`**，23 项必须全绿再提交。
3. **发给模型的表格格式与提示词是一体的**，改列名/列宽/小数位前先搜 `Resources/prompts*` 里的相关描述。
