# 贡献指南

感谢你关注 FA_desktop（产品名 **Finance Agent**）。本文说明如何构建、测试、提 issue / PR，以及改代码前必须遵守的约束。

更完整的工程说明见 [`docs/DEV.md`](docs/DEV.md)。Agent / 自动化技能约定见根目录 [`AGENTS.md`](AGENTS.md) 与 [`docs/agents/`](docs/agents/)。

## 环境

| 项目 | 要求 |
|---|---|
| 系统 | macOS 14+ |
| 工具链 | Swift 6+（`xcode-select --install` 即可，不必装完整 Xcode） |
| 依赖 | **零第三方依赖**（纯 SwiftPM + 系统框架） |

## 构建与运行

```bash
swift build                          # 调试构建
swift run FinanceAgent               # 构建并启动（开发迭代最快）
./Scripts/build_app.sh release       # release → dist/FinanceAgent.app
```

**不要并行跑 `swift build`。** SwiftPM 的 `.build` 有构建锁；并行构建会损坏 `DerivedSources/resource_bundle_accessor.swift`（常见报错：`missing inputs`）。若已踩坑，可 `touch Package.swift` 强制重新 planning。

## 测试与离线自检

```bash
swift test                           # XCTest（Tests/FinanceAgentTests）
swift run FinanceAgent --selftest    # 离线核心逻辑自检，不联网，秒级
```

`swift test` 与 `--selftest` **覆盖面不同**，不能互相替代：

- `swift test`：正式 XCTest 套件
- `--selftest`：启动路径上的快速不变量自检（`Util/SelfTest.swift`）

### 改动前必须跑离线自检

凡改动触及 **`AI/`**、**`Data/`**，或任何与业务不变量相关的逻辑，在认为完成之前必须：

```bash
swift run FinanceAgent --selftest
```

**全部检查必须通过** 再提交。不变量列表与理由见 [`docs/DEV.md`](docs/DEV.md) §四；自检覆盖项见 §八。

建议在提交前同时跑：

```bash
swift test
./Scripts/check_docs.sh              # 若改了用户文档（README / GUIDE / GLOSSARY）
```

## 发给模型的表格与提示词是绑定的

分析链路发给 LLM 的不是截图，而是程序渲染的 **K 线数值表** 与 **几何特征表**：

| 代码 | 职责 |
|---|---|
| `Sources/FinanceAgent/AI/KlineTableRenderer.swift` | K 线表（列名、列宽、小数位） |
| `Sources/FinanceAgent/AI/KlineFeatures.swift` | 每棒几何特征 |
| `Sources/FinanceAgent/Resources/prompts/` | 策略知识库（稳定提示词资产） |
| `Sources/FinanceAgent/Resources/prompts_internal/` | 输出契约、术语、立场等运行时片段 |

**改列名、列宽或小数位之前**，必须同步检查 `Resources/prompts/` 与 `Resources/prompts_internal/` 中对应描述。只改代码、不改提示词（或反过来）会让模型读错列，产生静默错误分析，而不是编译失败。

## 提示词冻结与 Strategy Version

提示词字节会进入 **Strategy Version**（策略版本），并按校准规则分割样本队列。样本积累窗口内改提示词、模型相关开关等，会开启新的 Calibration Cohort 并把样本量归零。改任何 `Resources/prompts*` 之前，请先读：

- [`docs/PHASE2.md`](docs/PHASE2.md)（提示词冻结纪律与范围裁定）
- [`CONTEXT.md`](CONTEXT.md) 中 **Strategy Version** / **Calibration Cohort** 词条

## 提 Issue

Issues 在 GitHub 上跟踪（仓库：`nineofoursyrup/FA_desktop`）。请优先使用 **Issue 模板** 新建。

模板会自动打上 `needs-triage`，进入维护者分流流程。本仓库只使用以下五个规范标签（见 [`docs/agents/triage-labels.md`](docs/agents/triage-labels.md)），**请勿自造标签名**：

| 标签 | 含义 |
|---|---|
| `needs-triage` | 待维护者评估 |
| `needs-info` | 等待报告人补充信息 |
| `ready-for-agent` | 规格完整，可由 agent 实现 |
| `ready-for-human` | 需要人工实现 |
| `wontfix` | 不会处理 |

领域术语请与 [`CONTEXT.md`](CONTEXT.md) / [`docs/GLOSSARY.md`](docs/GLOSSARY.md) 对齐，避免用词漂移。

## 提 Pull Request

1. 从最新 `main` 开分支。
2. 改动保持最小、可审查；**不要改提示词资源**，除非 issue 明确要求且你已理解 Strategy Version 影响。
3. 触及 `AI/` / `Data/` / 不变量相关代码时，PR 描述中注明已跑通 `--selftest`。
4. 勿并行 `swift build`；勿提交密钥、`.env` 或钥匙串导出。
5. 安全相关问题请走 [`SECURITY.md`](SECURITY.md)，不要在公开 issue / PR 中贴可利用细节。

本项目以 **GPL-3.0** 发布，见 [`LICENSE`](LICENSE)。

## 延伸阅读

| 文档 | 内容 |
|---|---|
| [`docs/DEV.md`](docs/DEV.md) | 架构分层、数据流、不变量、扩展点、模块地图 |
| [`docs/PHASE2.md`](docs/PHASE2.md) | 二期范围与提示词冻结 |
| [`AGENTS.md`](AGENTS.md) | Agent 技能入口（issue tracker、triage、domain） |
| [`docs/agents/`](docs/agents/) | 标签词汇、issue 操作约定、领域文档消费方式 |
| [`SECURITY.md`](SECURITY.md) | 漏洞报告渠道 |
