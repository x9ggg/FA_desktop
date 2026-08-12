# 使用手册（GUIDE）

已经决定用 Finance Agent 的人读这份手册。按**你正在做的事**组织：读到任意一节停下，都应拿到一层完整可用的能力。

| 你想… | 去 |
|---|---|
| 认清主窗口每个区域 | [一、看懂界面](#一看懂界面) |
| 从安装到第一次分析结论 | [二、跑通第一次](#二跑通第一次) |
| 换品种、换数据源、理解信任层级 | [三、选品种与数据源](#三选品种与数据源) |
| 配模型、门槛、通知与图表行为 | [四、调设置](#四调设置) |
| 报错、限流、数据在哪 | [五、出问题怎么办](#五出问题怎么办) |

术语速查见 [`GLOSSARY.md`](GLOSSARY.md)。工程架构与模块职责见 [`DEV.md`](DEV.md)。产品定位与免责声明见 [`README.md`](../README.md)。

---

## 一、看懂界面

主窗口大致分为控制条、状态与摘要区、左侧 K 线图、右侧侧边栏、底栏状态。

```
┌───────────────────────────────────────────────────────────────────┐
│ 控制条：数据源 交易所 品种 周期 | 获取数据 等待收盘 提交分析 持续跟踪 … ⚙ │
├───────────────────────────────────────────────────────────────────┤
│ 免责声明                                          距上次刷新: 3s   │
│ FlowBar：数据 ● 快照 ● 诊断 ● 决策 ● 追问 ●     （五步进度指示）   │
│ SummaryStrip：当前趋势│当前周期│下个周期│支撑区│阻力区（五张卡）   │
├──────────────────────────────────┬────────────────────────────────┤
│                                  │ 实时│决策树│决策│未来走势│评估│… │
│   K 线图（Canvas 自绘）           ├────────────────────────────────┤
│   蜡烛 + EMA20 + 四价线           │                                │
│   + 支撑阻力带 + 序号 + 十字光标   │      侧边栏内容                 │
├──────────────────────────────────┴────────────────────────────────┤
│ 状态栏：全局提示文案                       品种 · 周期    ● 连接状态 │
└───────────────────────────────────────────────────────────────────┘
```

### 控制条

| 控件 | 作用 |
|---|---|
| 品种输入框 | 输入任意代码后**回车**即应用；也可写 `交易所:代码` 精确指定 |
| **☰ / ☆** | ☰ 打开「我的品种 / 常用品种」（可增删）；☆ 把当前品种存入我的品种 |
| **获取数据** | 连接并开始持续刷新。改品种后**不会**自动切换，必须回车或点它才生效（改周期会立即切换） |
| **等待收盘** | 勾选后提交分析会等当前未收盘 K 线走完再开始，控制条显示倒计时 |
| **提交分析** | 运行两阶段分析。未配 Key / 分析中 / 切换中会禁用，鼠标悬停显示原因 |
| **持续跟踪** | 授权有界的 [Tracking Session](GLOSSARY.md#tracking-session)（你确认的、有次数与 token 预算上限的连续分析序列，默认关闭、重启不自动恢复）：在预算内每根 K 线收盘后再跑一轮 [Analysis Run](GLOSSARY.md#analysis-run)（一次由提交触发的不可变分析执行） |
| **图表实时更新** | 解除分析后的图表冻结，恢复实时刷新（保留决策叠加） |
| **恢复图表** | 恢复默认缩放（只显示最右 20 根） |

### K 线图

- **涨绿跌红**实心蜡烛；最右侧未收盘棒为**半透明虚线空心**，宽度略窄——即 [未收盘 K 线（Forming Bar）](GLOSSARY.md#技术指标与数据术语)（当前正在走、尚未定型，不参与 AI 分析）
- 奇数序号标注 `#1 #3 #5…`，`#1` = 最新**已收盘** K 线，与模型口中的 `K1` 严格对应
- 琥珀色 EMA20 折线；分析完成后若产生 [Reference Trading Plan（参考交易方案）](GLOSSARY.md#reference-trading-plan决策支持非自动执行)（条件性、不执行的参考价位方案，不是券商订单），叠加入场（蓝）/ TP1（绿）/ TP2（浅绿）/ 止损（红）四条虚线，标签吸附在视图左缘；支撑（绿）阻力（琥珀）虚线与区间填充带；最新棒处 ▲/▼ 方向箭头
- 交互：拖拽平移、滚轮 / 捏合缩放、双击复位、鼠标悬停十字光标显示价格与时间

### 侧边栏页签

| 页签 | 内容 |
|---|---|
| **实时** | 模型思考过程与正文的流式输出、上下文 token 进度条、追问输入框 |
| **决策树** | 走过的节点渲染成纵向流程图：节点卡片 + 未走分支虚线框 + 终点卡；可缩放，点节点看完整问题与理由 |
| **决策** | 市场诊断标签、[模型置信度](GLOSSARY.md#模型置信度)（未校准主观分，不是胜率）、结论条（盈亏比等）、四价、完整理由；若出现 [Immediate Opportunity Notice（即时机会提示）](GLOSSARY.md#immediate-opportunity-notice)（须自行重新核对当前价，不是可回放方案）会在此可见 |
| **未来走势** | 下一根 K 线方向概率、下一个市场周期 Top-3 概率及理由（属 [Model Forecast Probability（模型预测概率）](GLOSSARY.md#model-forecast-probability模型预测概率)，未校准） |
| **评估** | 事后对照：[Forecast Evaluation](GLOSSARY.md#forecast-evaluation)、[Next-Bar Forecast Accuracy](GLOSSARY.md#next-bar-forecast-accuracy)、[Cycle Forecast Accuracy](GLOSSARY.md#cycle-forecast-accuracy)、[Plan Replay Outcome](GLOSSARY.md#plan-replay-outcome)、[Preliminary Replay Win Rate](GLOSSARY.md#preliminary-replay-win-rate)、[Model Comparison](GLOSSARY.md#model-comparison)。历史准确率不预示未来表现；回放不是你的实盘成交 |
| **原始** | 每阶段发出的 system / user prompt、模型原始回复、校验信息（Key 已脱敏），可复制 |
| **调试** | 本次分析注入了哪些策略提示词文件 |

### 快捷键

| 快捷键 | 作用 |
|---|---|
| `⌘,` | 行情数据源设置 |
| `⇧⌘,` | 其他通用设置 |
| `⌘R` | 获取数据 |
| `⇧⌘↩` | 提交分析 |
| `⌘↩` | 发送追问（焦点在追问框时） |
| `⌘.` | 取消分析 / 取消等待收盘 |
| `⇧⌘L` | 恢复图表实时刷新（仅冻结时可用） |
| `⌘0` | 重置图表缩放 |
| `⌘1`～`⌘7` | 切换侧边栏页签（实时…调试） |
| `⌘F` / `⌘G` | 在实时页 / 原始页的大文本里查找 / 查找下一个 |
| `⇧⌘R` | 在 Finder 中显示本轮记录（[Analysis Trace](GLOSSARY.md#analysis-trace)） |
| `⇧⌘D` | 复制调试信息（全部轮次，Key 已脱敏） |

窗口位置与大小会自动记住。菜单栏还提供「AI 模型设置…」「打开记录目录」「恢复 Tracking Session」等入口。

---

## 二、跑通第一次

目标：在屏幕上看到完整一轮分析结论，而不是先比较所有数据源。

### 1. 环境

| 项目 | 要求 |
|---|---|
| 系统 | macOS 14 (Sonoma) 或更高 |
| 工具链 | Swift 6+（Xcode Command Line Tools 即可，**不需要完整 Xcode**） |
| 网络 | 能访问当前选定的行情数据源与所用的大模型 API（国内可能需代理） |
| API Key | DeepSeek 或任意 OpenAI 兼容接口的 Key |

检查工具链：`swift --version`。若没有，执行 `xcode-select --install`。

### 2. 构建与启动

```bash
cd FA_desktop
./Scripts/build_app.sh release     # 产出 dist/FinanceAgent.app
open dist/FinanceAgent.app
```

不想打包、只想跑起来看看：

```bash
swift run FinanceAgent             # 调试构建并直接启动
```

开发命令与自检见 [`DEV.md`](DEV.md)。

> 首次双击 `.app` 若提示「无法验证开发者」：右键 → 打开 → 仍要打开；
> 或执行 `xattr -d com.apple.quarantine dist/FinanceAgent.app`。

### 3. 配置 API Key

启动后打开 **AI 模型设置**（菜单或右上角 ⚙）：

| 字段 | 说明 |
|---|---|
| 服务商 | 下拉选择 DeepSeek / OpenAI / Grok / Kimi / 通义千问 / 智谱 GLM / Claude / 自定义，切换自动填入该家默认地址与模型 |
| 模型 | 默认 `deepseek-v4-flash`；旁边下拉有各家推荐模型，也可手填任意模型名 |
| Base URL | 随服务商自动填写（任何 OpenAI 兼容网关都可手填） |
| API Key | 在 https://platform.deepseek.com 申请（或你所选服务商的控制台）。**存入 macOS 钥匙串，不写入磁盘配置文件** |
| 启用 Thinking | 开启思考模式（推荐开启，分析质量明显更好） |
| 思考强度 | `low / medium / high / max`，默认 `high` |

更完整的服务商表见[第四节](#四调设置)。

### 4. 第一次分析（尽量少做决策）

新装默认只启用 [Official](GLOSSARY.md#official) 信任层级的行情源（提供方公开文档支持的 API；当前为 Binance，覆盖加密货币交易对，公开 K 线无需行情 Key）。其他源代码仍在包内，需要时在设置里显式开启——细节在[第三节](#三选品种与数据源)。

1. **选品种**：控制条中**直接输入任意代码**后回车，或点 ☰ 从「我的品种 / 常用品种」里选  
   （例如 `BTCUSDT`、`ETHUSDT`；若你已启用股票源，也可试 `600519`、`TSLA`、中文名等）  
   - 点 ☆ 可把当前品种存入「我的品种」  
   - 想精确指定交易所与代码就写 `交易所:代码`，如 `BINANCE:BTCUSDT`、`SSE:600519`
2. **选周期**：`1m`～`1M`，日内常用 `15m`
3. **确认行情绑定**：从候选卡片中确认一个 Market Data Provider 与序列——这是 [Series Binding](GLOSSARY.md#series-binding)（你显式确认的唯一行情身份）
4. 点 **获取数据** → 图表开始按刷新间隔实时更新；最右侧空心虚线蜡烛是未收盘 K 线
5. 点 **提交分析** → 图表冻结，右侧「实时」页开始流式输出模型的思考与结论  
   这一次完整执行即一次 Analysis Run
6. 分析完成后：
   - **决策**页看结论（下单方式、方向、入场 / 止损 / 双止盈、模型置信度、理由）
   - 图表自动叠加四条价位线、支撑阻力带、方向箭头（若有方案）
   - **决策树**页看模型走过的判断路径
   - 顶部五张卡片汇总趋势、当前 / 下一个市场周期、最近支撑阻力
   - **评估**页稍后会随目标棒收盘与回放规则陆续出现事后指标（不必第一天就盯）
7. 想追问就在「实时」页底部输入框提问（会自动附带与屏幕一致的 K 线表）

**两阶段在做什么（概念层）**：阶段一做市场诊断与闸门判断；若闸门判定不宜交易，程序可直接合成「不下单」而不调用阶段二。闸门通过后再按诊断路由策略文件，进入阶段二给出参考价位与路径。发给模型的是数值表与几何特征，不是截图。更精确的调用链与校验规则以 [`DEV.md`](DEV.md) 为准——本手册不重复维护分析流程图。

### 为什么分析后图表少一根 K 线

未收盘棒的 OHLC 还在变，若送给模型会导致结论前后矛盾；所以分析快照（[Analysis Snapshot](GLOSSARY.md#analysis-snapshot)）只含已收盘棒。图表冻结后同步隐藏那根空心棒，保证屏幕上的 `#1` 与模型口中的 `K1` 是同一根。这不是丢数据，也不是 bug。

分析会暂时冻结实时刷新；点 **图表实时更新**（或 `⇧⌘L`）可在保留决策叠加的前提下恢复。

---

## 三、选品种与数据源

当你需要股票、港股、美股，或对当前源的延时 / 连续性不满意时，再读这一节。

### 信任层级（Provider Trust Tier）

界面候选与设置会标明数据源可信等级（不是「价格更准」的打分）：

| 等级 | 含义 |
|---|---|
| [Official](GLOSSARY.md#official) | 提供方公开文档并支持的 API（开源默认启用路径以此为主，例如 Binance） |
| [Community](GLOSSARY.md#community) | 社区维护的集成，底层来源可辨，但不享有提供方服务承诺 |
| [Unofficial](GLOSSARY.md#unofficial) | 未文档化、逆向或抓取类集成；中断与授权风险由你自行承担 |

### 市场覆盖与能力差异

本版使用免注册的 **Initial Provider Portfolio**。A 股、港股、美股各有主源和备源；备源只作为用户确认后的候选，**不会**自动接管当前行情绑定。

| 市场 | 主源 | 备源 | 第三备 / 限制 |
|---|---|---|---|
| A 股 | 东方财富（Unofficial） | 腾讯财经（Unofficial） | 新浪财经（Unofficial，仅日内 raw） |
| 港股 | 东方财富（Unofficial） | 腾讯财经（Unofficial） | 新浪财经（Unofficial，仅日内 raw） |
| 美股 | 东方财富（Unofficial） | 新浪财经（Unofficial，丢弃盘后 bar） | 腾讯财经（Unofficial，仅日线） |
| 加密 | Binance（Official） | — | 公开 K 线无需 Key，仅覆盖 Binance 交易对 |

TradingView 兼容源仍可作为覆盖面较广的候选，但信任层级为 **Unofficial**。东财、腾讯财经、新浪财经以及 TradingView 兼容源都属于 Unofficial：接口未由服务商公开文档和保证，可能中断或改变；候选卡片会显示数据源可信等级与已知限制。主备顺序来自 ADR-0054 的能力矩阵，实际可用周期、延时、连续性和复权规则以候选卡片为准。

能力差异会影响候选资格：

- 东财覆盖三类股票市场，支持 `1/5/15/30/60m` 日内周期
- 腾讯财经的美股不提供日内数据
- 新浪财经提供 `5/15/30/60m` 日内 raw 数据且无复权，美股盘后 bar 会被丢弃
- 三家 REST 源通过轮询取数；TradingView 兼容源仍使用 WebSocket

新装默认**仅启用** Official 源；要在股票市场上跑，请先到 **行情数据源** 设置中显式启用对应 Unofficial 源，并阅读界面上的限制说明。

### 绑定与切换：没有自动 failover

表中的「备源」**不是** failover。当前 [Series Binding](GLOSSARY.md#series-binding) 的行情请求只发给你确认的一个数据源；数据源故障时刷新会停止，应用只提示可切换的候选，必须由你显式确认 [Series Switch](GLOSSARY.md#series-switch)。

切换会：

1. 过期旧的 [Reference Trading Plan](GLOSSARY.md#reference-trading-plan决策支持非自动执行)（变为 [Expired Trading Plan](GLOSSARY.md#expired-trading-plan)）
2. 从新的 [Analysis Run](GLOSSARY.md#analysis-run) 与新的 [校准样本组](GLOSSARY.md#校准样本组) 开始累计准确率 / 回放频率
3. **不会**静默用旧源补数据或拼接多源

### 品种解析与候选确认

输入代码或中文名称后，应用通过行情数据源的搜索 / 解析接口生成候选摘要，而不是在客户端凭格式猜市场。候选卡片会并列显示数据源、Provider Trust Tier、周期、最新已收盘 K 线时间与延时、连续性、凭据要求和复权规则，供你确认 Series Binding。

东财搜索失败时，符号搜索可以降级到腾讯 smartbox；这是 **Provider Search Degradation**，只影响候选发现，不产生 K 线，也不会改变已确认绑定的数据源。搜索接口都失败时会显示错误，不会静默给出空候选。

绑定确认后，行情请求只发送给这个用户选定的数据源。不要把候选排序或搜索降级理解成自动换源。

---

## 四、调设置

### AI 模型设置

模型 / Base URL / API Key / 启用 Thinking / 思考强度。字段说明见[第二节](#3-配置-api-key)。

### 支持的模型服务商

设置里选服务商即自动填好地址与模型，也可全部手填：

| 服务商 | Base URL | 默认模型 | 思考参数 |
|---|---|---|---|
| DeepSeek | api.deepseek.com | `deepseek-v4-flash` | `thinking.adaptive` + `output_config.effort` |
| OpenAI | api.openai.com/v1 | `gpt-5.1` | `reasoning_effort`（用 `max_completion_tokens`） |
| Grok (xAI) | api.x.ai/v1 | `grok-4` | 仅 mini 类模型发 `reasoning_effort` |
| Kimi (Moonshot) | api.moonshot.cn/v1 | `kimi-k2-0905-preview` | 由模型名决定，不发参数 |
| 通义千问 | dashscope 兼容模式 | `qwen-plus` | 顶层 `enable_thinking` |
| 智谱 GLM | open.bigmodel.cn/api/paas/v4 | `glm-4.6` | `thinking.type` |
| Claude | 自填网关地址 | `claude-opus-5` | 4.6+/5 用 `thinking.adaptive`；4.5 及更早用 `budget_tokens` |
| 自定义 | 自填 | 自填 | 只发 `reasoning_effort` |

任何服务商都不发送 `temperature` / `top_p` 等采样参数（与思考模式不兼容）；若某模型拒收 `reasoning_effort`、`thinking` 或某个 max tokens 字段名，客户端会自动去掉该参数重试一次。

### 其他通用设置

| 分组 | 项目 | 说明 |
|---|---|---|
| 交易决策 | 置信度门槛 | 交易置信度低于此值时结论强制显示「不下单」（默认 40） |
| | 交易倾向 | 保守 / 均衡 / 激进 / 极度激进，影响阶段二的下单积极程度（[交易倾向（Decision Stance）](GLOSSARY.md#交易决策与风险)） |
| | 参考方案提醒 | 出现参考交易方案时播提示音并自动跳到「决策」页 |
| | 即时机会本地通知 | 出现 [Immediate Opportunity Notice](GLOSSARY.md#immediate-opportunity-notice) 时发 macOS 系统通知（不带价位；可在设置关闭） |
| | 下根 K 线预期 | 关闭可省 token |
| 分析行为 | 分析 K 线数 | 送给模型的已收盘 K 线根数（默认 100） |
| | 增量最大新增 | **本版尚未启用**（控件已置灰） |
| 图表与界面 | 刷新间隔 | 默认 1000ms。所选数据源都可能限流；TradingView 匿名访问和 REST 源尤其不应高频请求，日线建议 3000ms 以上 |
| | 分析后自动恢复图表实时刷新 | 分析结束后是否自动解除图表冻结（默认开启） |
| | 上下文警告阈值 | token 用量进度条变色阈值 |
| | 字号 | 实时输出窗口字号、K 线序号字号 |
| TradingView 登录 | 账号 / 密码 | **本版尚未启用**（一律匿名访问）；仅适用于 TradingView 兼容源，遇限流请调大刷新间隔或用代理 |

### 行情数据源设置

可查看各源的信任层级与已知限制，并显式启用 / 停用。默认仅 Official（Binance）；启用 Unofficial 源前请阅读界面说明。换源不会自动完成——仍须在工作台对候选做 Series Switch 确认。

---

## 五、出问题怎么办

### 常见问题

**分析报错 `The supported API model names are deepseek-v4-pro or deepseek-v4-flash`**  
DeepSeek 已下线 `deepseek-chat`，在 AI 模型设置里改成 `deepseek-v4-flash` 或 `deepseek-v4-pro`。

**取不到数据 / 超时**  
① 确认网络能访问当前选定的数据源与大模型 API（国内可能需要代理）；② 小周期（1m/5m）更易触发限流，可先用 15m 以上测试；③ 把刷新间隔调大到 3000ms。

东财、腾讯财经、新浪财经等 Unofficial REST 源可能返回 HTTP 429/403、空响应、跳转脚本或 `Too Many Requests`。应用会把这些传输信号标记为**推断限流**，暂停该数据源、停止受影响 Series Binding 的持续跟踪与新分析，**不会**自动切换备源，也不会补跑错过的 Analysis Run。状态栏会显示「推断限流」和本地剩余等待，固定退避为 60s / 300s / 900s，成功取数后重置；如需更换数据源，请显式确认 Series Switch。

**提示「K线数据不足」**  
刷新循环需要几秒填满缓冲区，等状态栏提示数据就绪；或把「分析 K 线数」调小。

**提交分析按钮点不动**  
悬停看提示原因：通常是未配 API Key、正在分析中、或正在等待 K 线收盘。

**分析结论总是「不下单」**  
这通常是正常的——阶段一闸门判定环境不适合交易时会直接短路；也可能是数据质量闸门给出 [Data-Quality No-Plan](GLOSSARY.md#data-quality-no-plan)（未调用模型）。也检查一下置信度门槛是否设得过高。

**图表不再刷新**  
分析会冻结图表，点 **图表实时更新** 恢复；也可在设置里开启「分析后自动恢复图表实时刷新」。

**评估页长时间没有准确率 / 回放数字**  
下一棒评估要等目标棒收盘；周期评估按声明规则等待固定根数收盘棒；方案回放要等 [Entry Window](GLOSSARY.md#entry-window) 与后续路径可判定。任意样本量都会展示，但低样本会有警告——这不等于校准承诺。

### 数据目录

默认 `~/Library/Application Support/FA_desktop/`：

```
config/settings.json           # 全部配置（API Key 不在此，存钥匙串）
config/tv_symbol_aliases.json  # 自定义品种名称别名 {"名称": ["交易所","代码"]}
records/pending/               # 每次分析的完整记录 JSON + 追问 .followups.jsonl
trade_records/                 # 本地预留目录（随应用数据根创建）
logs/
```

- 设环境变量 `FA_DESKTOP_ROOT=<目录>` 可改用其他本地数据根，以复用已有记录
- 菜单 **在 Finder 中显示本轮记录**（`⇧⌘R`）可直接打开当前 [Analysis Trace](GLOSSARY.md#analysis-trace)
- 菜单 **打开记录目录** 可浏览全部落盘记录

落盘前 API Key 会脱敏。不要把未脱敏的调试导出分享到公开场合。

### 还需要查什么

| 需求 | 文档 |
|---|---|
| 屏幕上某个英文词是什么意思 | [`GLOSSARY.md`](GLOSSARY.md) |
| 价格行为形态 / 通道 / H1H2 等 | [`GLOSSARY.md` A 组](GLOSSARY.md#a-组--交易术语) |
| 代码结构、自检、如何加数据源 | [`DEV.md`](DEV.md) |
| 产品边界与一句话定位 | [`README.md`](../README.md) |

---

**免责声明**：本工具仅供学习与研究，不构成投资建议。不连接券商、不执行下单；所有价位仅为参考，须自行核对当前价；历史准确率不预示未来表现。交易有风险，决策后果自负。
