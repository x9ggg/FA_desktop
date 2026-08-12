# FA_desktop — Finance Agent (macOS desktop)

A **price-action** Decision Support tool for discretionary traders. It reads K-line (candlestick) data from a confirmed market-data provider, sends structured numeric tables and pre-computed geometric features to an LLM for **two-stage analysis** (market diagnosis → Reference Trading Plan), overlays entry / stop / take-profit reference levels on the chart, and supports free-form questions after analysis.

**The UI and analysis output are Chinese.** The strategy knowledge base (~29 prompts) is Chinese-only and is not translated. This page is a short English summary for international passers-by so you can decide in ~30 seconds whether the project is meant for you. Full product documentation stays in Chinese: [README.md](README.md).

## Disclaimer

- **Does not connect to a broker and does not place orders**: it only outputs analysis conclusions and reference price levels; decisions and consequences are yours.
- **All price levels are reference only**: recheck against the current price yourself; stale numbers are not execution instructions.
- **Historical accuracy does not predict future performance**: numbers on the Evaluation page are for post-hoc comparison, not a guarantee on the next trade.

## What it can / cannot do

**Can:**

- Not screenshot vision: the model receives numeric tables and geometric features, not images.
- Built-in price-action strategy library; decision paths can be traced on the Decision Tree page.
- **Shows its own forecast accuracy**: displayed at any sample size, with sample size, 95% confidence interval, and a low-sample warning — never hides the percentage because *n* is small.
- **Preliminary Replay Win Rate**: within the same calibration cohort, the win frequency of path-decidable primary replay outcomes — also with *n*, CI, and low-sample warning. It is not your live trading performance and not a calibration promise.

**Cannot:**

- No broker connection, does not place orders, no position-size / lot calculation.
- Does not present **Model Confidence** or uncalibrated **Model Forecast Probability** as live performance.
- Market-data sources do not auto-switch on failure: switching requires your explicit confirmation and expires the current **Reference Trading Plan**.

## Quick start

Default market data is **Binance Official** (public K-lines, no key). Other sources can be enabled in Settings; details are in the Chinese [user guide](docs/GUIDE.md) (not translated).

### 1. Install

| Item | Requirement |
|---|---|
| OS | macOS 14+ |
| Toolchain | Swift 6+ (`xcode-select --install` is enough; full Xcode is not required) |
| API Key | DeepSeek or any OpenAI-compatible endpoint |

```bash
cd FA_desktop
./Scripts/build_app.sh release   # → dist/FinanceAgent.app
open dist/FinanceAgent.app
```

For a debug run: `swift run FinanceAgent`. If macOS says the developer cannot be verified: right-click → Open; or `xattr -d com.apple.quarantine dist/FinanceAgent.app`.

### 2. Configure API Key

After launch: **⚙ → AI 模型设置** — pick a provider, enter the API Key (stored in the macOS Keychain). Thinking mode is recommended.

### 3. Symbol and interval

In the control bar, enter a code and press Return (e.g. `BTCUSDT`, `ETHUSDT`), pick an interval (intraday often `15m`), click **获取数据**. The hollow dashed candle on the far right is the still-forming bar and is not used in analysis.

### 4. Submit analysis and read results

Click **提交分析**. When done: the **决策** page for the conclusion and four reference prices; chart overlays; the **评估** page for cumulative forecast accuracy and replay metrics; free-form questions at the bottom of the **实时** page.

Full UI walkthrough, settings, provider trust tiers, and troubleshooting live in Chinese [`docs/GUIDE.md`](docs/GUIDE.md). Terminology: Chinese [`docs/GLOSSARY.md`](docs/GLOSSARY.md). Neither is translated.

## Further reading (Chinese)

| Document | Audience |
|---|---|
| [README.md](README.md) | Full Chinese landing page (same scope as this summary, more native wording) |
| [`docs/GUIDE.md`](docs/GUIDE.md) | People who decided to use it: UI, first analysis, data sources, settings, FAQ |
| [`docs/GLOSSARY.md`](docs/GLOSSARY.md) | Look up terms (trading + UI, one file) |
| [`docs/DEV.md`](docs/DEV.md) | Developers: architecture, invariants, module map |
| [`docs/PHASE2.md`](docs/PHASE2.md) | Phase-two roadmap and scope rulings |
| [`CONTEXT.md`](CONTEXT.md) · [`docs/adr/`](docs/adr/) | Product constraints and architecture decision records |

## License

Released under **AGPL-3.0** — see [`LICENSE`](LICENSE). For learning and research only; not investment advice.
