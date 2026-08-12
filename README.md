# FA_desktop — Finance Agent（macOS 桌面版）

面向主观交易者的 **价格行为（Price Action）AI 辅助决策工具**。从已确认的行情数据提供方读取 K 线，把结构化数值表与程序预计算的几何特征送入大模型做**两阶段分析**（市场诊断 → 交易决策），在图表上叠加入场／止损／止盈参考位，并支持分析后自由追问。

English summary for international passers-by: [`README.en.md`](README.en.md).

## 免责声明

- **不连接券商、不执行下单**：只输出分析结论与参考价位，决策与后果由你自己承担。
- **所有价位仅为参考**：须自行核对当前价；过时数字不能当执行指令。
- **历史准确率不预示未来表现**：评估页数字用于事后对照，不是对下一笔的保证。

## 能做什么 / 不能做什么

**能：**

- 不是截图识图：发给模型的是数值表格与几何特征，不是图片。
- 内置价格行为策略库；决策路径可在「决策树」页追溯。
- **展示自己的预测准确率**：任意样本量都显示，附样本量、95% 置信区间与低样本警告，从不因 n 小而藏百分比。
- **方案回放初步胜率（Preliminary Replay Win Rate）**：同一校准样本组内、路径可判定的主回放结果胜出频率，同样附 n、CI 与低样本警告——它不是你的实盘胜率，也不是校准承诺。

**不能：**

- 不连券商、不下单、不算仓位手数。
- 不把「模型置信度」或未校准的「模型预测概率」冒充胜率。
- 数据源不会在故障时自动换源：切换须你显式确认，并会过期当前参考交易方案。

## 快速开始

默认行情为 **Binance Official**（公开 K 线、免 Key）。其他数据源可在设置中自行启用，见 [使用手册](docs/GUIDE.md)。

### 1. 安装

| 项目 | 要求 |
|---|---|
| 系统 | macOS 14+ |
| 工具链 | Swift 6+（`xcode-select --install` 即可，不必装完整 Xcode） |
| API Key | DeepSeek 或任意 OpenAI 兼容接口 |

```bash
cd FA_desktop
./Scripts/build_app.sh release   # → dist/FinanceAgent.app
open dist/FinanceAgent.app
```

调试直接跑：`swift run FinanceAgent`。首次打开若提示无法验证开发者：右键 → 打开；或 `xattr -d com.apple.quarantine dist/FinanceAgent.app`。

### 2. 配置 API Key

启动后 **⚙ → AI 模型设置**：选服务商、填 API Key（存入 macOS 钥匙串）。推荐开启 Thinking。

### 3. 选品种与周期

控制条输入代码回车（如 `BTCUSDT`、`ETHUSDT`），选周期（日内常用 `15m`），点 **获取数据**。图表最右侧空心虚线蜡烛为未收盘 K 线，不参与分析。

### 4. 提交分析并看结果

点 **提交分析**。完成后：「决策」页看结论与参考四价；图表叠加价位线；「评估」页事后累积准确率与回放指标；可在「实时」页底部追问。

完整界面、设置、数据源信任层级与排错见 [`docs/GUIDE.md`](docs/GUIDE.md)。

## 当前未实现

真实缺口（细节与优先级见 [`docs/PHASE2.md`](docs/PHASE2.md)）：

1. **演示模式**（内置 fixture + 可回放自己的记录；需样本积累）
2. **TradingView 登录换 token**（当前匿名访问；限流时调大刷新间隔或使用代理）

已砍且不会做回：增量分析、经验库注入 prompt、决策树路径动画、第三方推送渠道（已改为本地通知）。

## 文档导航

| 文档 | 读者 |
|---|---|
| [`docs/GUIDE.md`](docs/GUIDE.md) | 已决定使用的人：界面、第一次分析、数据源、设置、FAQ |
| [`docs/GLOSSARY.md`](docs/GLOSSARY.md) | 查术语（交易词 + 界面词，两组一文件） |
| [`docs/DEV.md`](docs/DEV.md) · [`CONTRIBUTING.md`](CONTRIBUTING.md) | 开发者：架构、不变量；构建 / 测试 / 贡献约定 |
| [`SECURITY.md`](SECURITY.md) | 漏洞报告渠道 |
| [`docs/PHASE2.md`](docs/PHASE2.md) | 二期路线与范围裁定 |
| [`CONTEXT.md`](CONTEXT.md) · [`docs/adr/`](docs/adr/) | 产品约束与架构决策记录 |

## 许可证

本项目以 **GPL-3.0** 发布，详见 [`LICENSE`](LICENSE)。仅供学习与研究，不构成投资建议。
