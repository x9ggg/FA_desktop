# Finance Agent

Finance Agent is a price-action market analysis and reference trading-plan product for discretionary traders. It supports human judgment; it does not own the final trading decision or execute orders.

## Language

### Authority

**Analysis Conclusion（分析结论）**:
The product's structured interpretation of a closed-bar market snapshot, including market structure, direction, confidence, and supporting evidence.
_Avoid_: AI decision, trading decision

**Reference Trading Plan（参考交易方案）**:
A conditional, non-executing plan that contains a limit or breakout trigger, direction, entry, stop-loss, and take-profit levels for a specific analysis snapshot, but never a market order, quantity, or currency exposure.
_Avoid_: Order, trade instruction, 下单机会

**Immediate Opportunity Notice（即时机会提示）**:
A warning that the snapshot suggested immediate action but current price must be rechecked by the trader; it is not a reference trading plan and cannot be replayed.
_Avoid_: Market order, current-price instruction, reference trading plan

**Trading Decision（交易决策）**:
The discretionary trader's choice to accept, modify, postpone, or reject a reference trading plan and assume the resulting risk. Only the trader makes this decision.
_Avoid_: Model decision, program decision

**Trader Plan（交易者方案）**:
An immutable user-authored or user-modified plan linked to a source analysis run, preserving its differences from the reference trading plan and evaluated separately.
_Avoid_: Edited reference plan, model plan, hidden override

**Plan Adoption（方案采纳）**:
The trader's explicit choice to accept a reference trading plan unchanged or create a trader plan from it; adoption does not imply execution.
_Avoid_: Order placement, automatic acceptance, model decision

**Position Sizing（仓位规模）**:
The trader-owned decision about quantity or currency exposure based on account state and portfolio risk; it is outside a reference trading plan.
_Avoid_: Suggested lots, automatic quantity, model allocation

**Discretionary Trader（主观交易者）**:
The primary user: a person who understands basic price action, stops, and trading risk, evaluates the analysis conclusion, and retains final authority over risk-taking and execution.
_Avoid_: Beginner seeking an automatic answer, automated trader, execution agent

**Decision Support（决策支持）**:
A structured second opinion that helps a discretionary trader challenge and review their own market reading without replacing it.
_Avoid_: Automatic answer, trade call, autonomous decision

### Plan lifecycle

**Market Instrument（市场品种）**:
The resolved tradable identity defined by its market-data source, exchange, and source symbol.
_Avoid_: Search text, display name, unqualified symbol

**Market Data Provider（行情数据提供方）**:
An external service that supplies one or more market series with its own symbols, sessions, adjustments, latency, and access guarantees.
_Avoid_: Exchange, instrument alias, interchangeable feed

**Provider Trust Tier（数据源可信等级）**:
A required visible three-level classification: **Official** for an API documented and supported by its provider, **Community** for a community-maintained integration with identifiable underlying provenance but no provider service guarantee, and **Unofficial** for an undocumented, reverse-engineered, or scraped integration with explicit interruption and authorization risk. It communicates trust expectations without presenting community or unofficial access as guaranteed service.
_Avoid_: Data-quality score, provider ranking, hidden implementation detail

**Eligible Market Data Provider（可用行情提供方）**:
An official, community-maintained, or unofficial provider admitted by product policy with an explicit provider trust tier and preserved provenance; its snapshots may support analysis and evaluation only after passing the same data-quality gate as every other provider.
_Avoid_: Interchangeable feed, unlabeled unofficial source, guaranteed service

**Initial Provider Portfolio（首批数据源组合）**:
The supported credential-free provider set (ADR-0054): Eastmoney (A-share / Hong Kong / US market-scoped descriptors), Tencent Finance and Sina Finance as equity backups when admitted, Binance as an Official crypto-exchange source, and the existing TradingView compatibility integration as an Unofficial broad-coverage source. Credentialed providers (Twelve Data, Tushare Pro) are not part of the portfolio.
_Avoid_: Provider failover chain, merged feed, permanent provider limit

**Provider Credential（数据源凭据）**:
A provider-specific secret such as an API key or token. The current portfolio is credential-free; when a future paid source is admitted, secrets would be stored only in macOS Keychain with configured state visible and the secret never displayed or recorded. AI model keys remain a separate Settings concern.
_Avoid_: JSON setting, trace field, logged request header

**Provider Request Summary（数据源请求摘要）**:
A minimal readable, non-secret trace record containing provider identity, trust tier, market-series parameters, request time, and adapter version while excluding credentials, sensitive headers, raw provider responses, and response hashes.
_Avoid_: Raw authenticated request, API key, unredacted debug dump

**Snapshot Provenance（快照来源信息）**:
The minimum evidence stored in an analysis JSON: the exact normalized closed bars supplied to the model plus provider, trust tier, instrument, timeframe, adjustment policy, request time, and adapter version. It is sufficient to reconstruct what the model saw without maintaining a raw-response archive.
_Avoid_: Raw API archive, response checksum, provider cache dump

**Provider Rate-Limit Pause（数据源限流暂停）**:
A provider-specific paused state entered when a quota or request-rate limit is reached—either reported by the provider or **inferred** from transport signals (HTTP 429/403, consecutive empty bodies, redirect scripts, plain-text Too Many Requests). It displays whether the limit was inferred, the reason, and remaining local fixed-backoff wait, stops tracking and new analysis for that binding, and may resume market refresh after the wait without switching source or backfilling missed analysis runs.
_Avoid_: Provider failure fallback, silent retry loop, automatic missed-run replay

**Provider Adapter（数据源适配器）**:
The product boundary that translates one eligible market data provider into Finance Agent's market-series contract while preserving provider identity, trust tier, and limitations.
_Avoid_: Data source fallback, merged feed, provider-neutral data

**Instrument Alias（品种别名）**:
A user-facing name or input token that resolves to a market instrument but is never used as the instrument's provenance identity.
_Avoid_: Market instrument, data identity

**Provider Search Degradation（数据源符号搜索降级）**:
A search-only fallback from one symbol-suggest endpoint to another (for example Eastmoney suggest → Tencent smartbox) when the primary search fails. It produces Provider Candidate Summary cards only, never bars or Analysis Snapshot input, and never replaces the Market Data Provider on a confirmed Series Binding; after binding, every market-data request still goes only to the user-confirmed provider. Both search sources failing must report a visible error rather than a silent empty list. This is not market-data failover (ADR-0010 / ADR-0041 / ADR-0048).
_Avoid_: Provider failover, bar splice, automatic Series Switch, silent empty candidates

**Market Series（行情序列）**:
The exact data series selected by a market instrument, timeframe, trading-session rules, and adjustment policy.
_Avoid_: Symbol, chart name

**Price Adjustment Policy（价格复权规则）**:
The immutable price treatment attached to a market series: intraday equity bars default to raw as-traded prices, while daily and higher equity bars default to forward-adjusted history anchored to the latest market price; the selected policy remains visible and participates in cohort identity.
_Avoid_: Hidden adjustment, mixed raw and adjusted bars, display-only option

**Derived Market Series（派生行情序列）**:
A market series deterministically aggregated from closed lower-timeframe bars supplied by the same provider under a known trading calendar and versioned aggregation rule; its derived status and source timeframe remain visible in provenance.
_Avoid_: Native provider interval, interpolation, cross-provider splice

**Unsupported Derived Interval（不可合成周期）**:
A requested interval that cannot be safely aggregated because lower-timeframe bars are insufficient, the session calendar is unknown, or the intended boundaries cannot be established; it cannot support analysis.
_Avoid_: Best-effort interval, padded series, approximate timeframe

**Candidate Market Series（候选行情序列）**:
A market series discovered by automatic probing and presented for confirmation; discovery alone does not authorize it for analysis.
_Avoid_: Selected series, active feed

**Series Binding（行情绑定）**:
The user's explicit selection of exactly one resolved market series from exactly one market-data provider as the data identity for subsequent snapshots and analysis runs; it is never assembled from, averaged with, or automatically replaced by another provider.
_Avoid_: Auto-probe result, implicit fallback, merged feed, provider failover

**Persistent Series Binding（持久行情绑定）**:
A remembered mapping from a user input alias and timeframe to a previously confirmed series binding; reopening the application may restore it with provider identity and trust tier visible, but provider failure requires an explicit new choice.
_Avoid_: Automatic provider selection, hidden cache, failover permission

**Provider Comparison（数据源对比）**:
A side-by-side inspection of candidate market series from different providers for coverage, freshness, continuity, and other declared quality signals without combining their bars or treating them as one calibration cohort.
_Avoid_: Feed blending, price averaging, automatic source selection

**Provider Candidate Summary（数据源候选摘要）**:
A compact selection card that shows provider and trust tier, native or derived interval, latest closed-bar time and delay, continuity status, and credential or paid-access requirement. Official providers sort first, but no opaque composite score selects on the user's behalf.
_Avoid_: Best source badge, hidden ranking score, automatic binding

**Series Switch（行情切换）**:
An explicit user-authorized change from one series binding to another, including a provider change, that expires the old plan and causes later analysis to create a new run and a separate calibration cohort.
_Avoid_: Retry, failover, silent fallback

**Tracking Session（持续跟踪会话）**:
A user-authorized, bounded sequence of analysis runs for one series binding, disabled by default and never resumed automatically after an application restart.
_Avoid_: Permanent background mode, global auto-analysis

**Tracking Budget（跟踪预算）**:
The explicit maximum run count and token allowance for one tracking session, with an optional estimated-cost allowance only when the user supplies a price table; exhaustion, repeated failure, or a binding fault pauses the session.
_Avoid_: Warning threshold, unlimited quota

**Analysis Snapshot（分析快照）**:
An immutable set of exact normalized closed bars from one market series, identified by that series and the closing time of K1, persisted with snapshot provenance and used as the sole market input for one analysis.
_Avoid_: Live chart, current market

**Eligible Analysis Snapshot（合格分析快照）**:
An analysis snapshot that passes the data-quality gate for ordered unique timestamps, valid OHLC values, freshness, and expected-session continuity and may therefore be used for plan generation.
_Avoid_: Sufficient row count, visible chart, partially valid snapshot

**Market Data Freshness（行情新鲜度）**:
Whether the latest closed bar arrived within two expected bar-close intervals under the market series' trading calendar; a forming bar does not refresh it, and an unknown calendar cannot establish freshness.
_Avoid_: Last network response, forming-bar timestamp, wall-clock age alone

**Canonical Bar Time（规范棒时间）**:
The UTC epoch timestamp that identifies a bar in traces and exports, accompanied by the market series' IANA timezone for interpretation.
_Avoid_: Unzoned wall time, formatted label, device-local identity

**Market Display Time（行情显示时间）**:
The exchange-local rendering of canonical bar time shown by default on charts with an explicit timezone label; user-local time may appear as secondary context.
_Avoid_: UTC wall clock, unlabeled local time

**Data-Quality No-Plan（数据质量不足）**:
A no-plan outcome caused by an ineligible analysis snapshot; the underlying bars may still be displayed for inspection but cannot support a reference trading plan.
_Avoid_: Model no-plan, analysis failure, empty chart

**Current Reference Trading Plan（当前参考交易方案）**:
A reference trading plan whose analysis snapshot still contains the latest closed bar for its symbol and timeframe.
_Avoid_: Active order, open trade

**Expired Trading Plan（已过期方案）**:
A reference trading plan whose entry window ended or which was superseded by the next closed bar for its market series; it is retained only for review and must not be presented as current.
_Avoid_: Current plan, active plan

**Continued Trading Plan（延续方案）**:
A new reference trading plan that explicitly re-evaluates and carries forward parts of an earlier plan against a newer analysis snapshot.
_Avoid_: Persisted overlay, unchanged old plan

**Entry Window（入场窗口）**:
The period from an analysis snapshot's K1 close through the close of the next bar in which a reference trading plan may hypothetically trigger entry.
_Avoid_: Trade lifetime, indefinite signal

**Planned Entry Price（计划入场价）**:
The trigger or limit price stated by a reference trading plan before later market data is observed.
_Avoid_: Fill price, current quote

**Replay Fill Price（回放成交价）**:
The hypothetical entry price produced by replay rules: a favorable opening price for a gapped limit entry, or an adverse opening price for a gapped breakout entry, otherwise the planned entry price.
_Avoid_: Planned entry, broker fill, realized execution

**Replay Exit Price（回放退出价）**:
The hypothetical exit price produced by replay rules: an adverse opening price when price gaps through the stop, a favorable opening price when it gaps through TP1, otherwise the touched stop or TP1 price.
_Avoid_: Planned exit, broker fill, realized execution

**Replay Position（回放持仓）**:
A hypothetical position created when a reference trading plan triggers within its entry window and evaluated independently against the plan's original exits.
_Avoid_: User position, current plan, realized trade

**Holding Horizon（最大持有期）**:
The maximum number of bars after hypothetical entry during which a replay position is evaluated for TP1 or stop-loss, assigned by the applicable replay-policy version rather than chosen by the model.
_Avoid_: Indefinite holding, wall-clock expiry

**Timed-out Replay（超时未决）**:
A replay position that reaches its holding horizon without touching TP1 or stop-loss; it has no profit or loss label.
_Avoid_: Break-even, loss, open forever

**Unfilled Expiry（未成交过期）**:
The replay result when no entry is triggered before the entry window closes.
_Avoid_: Loss, no-plan result

**Output Normalization（输出规范化）**:
A meaning-preserving correction that makes a model output conform to the product's result contract, such as fixing representation, price ticks, or clearing prices from a no-plan result.
_Avoid_: Direction override, new plan, changed thesis

**Program Safety Gate（程序安全闸门）**:
A deterministic rule that may veto a reference trading plan or make an outcome more conservative but cannot invent a plan or reverse its direction.
_Avoid_: Program decision, hidden rewrite

**Analysis Conflict（结论冲突）**:
A substantive disagreement between the model conclusion and a deterministic program assessment; it is shown with both sides' evidence and produces no current reference trading plan.
_Avoid_: Normalized result, silently corrected decision

**Contract Retry（契约重试）**:
An automatic repeat model call used only to repair output-contract failures such as malformed JSON, missing fields, or invalid enum values; one analysis run permits at most two.
_Avoid_: Changed opinion, conflict retry, answer shopping

**Terminal Analysis Failure（终止失败）**:
The end state after allowed contract retries are exhausted, preserving every attempt in the trace and producing no reference trading plan.
_Avoid_: Synthesized plan, partial success

**Plan Eligibility（方案资格）**:
Whether an analysis run may emit a current reference trading plan after data sufficiency, program safety gates, and analysis conflicts are evaluated; model confidence alone does not determine eligibility.
_Avoid_: Confidence threshold, win-rate gate

**No-Plan Outcome（无方案结果）**:
A terminal analysis outcome that emits no current reference trading plan and identifies its source reason, such as a model conclusion, program safety gate, analysis conflict, or terminal failure.
_Avoid_: Generic no-trade, hidden veto, failed plan

### Evidence

**Market Evidence（市场依据）**:
The closed bars and deterministic derived features contained in an analysis snapshot and cited to support an analysis conclusion.
_Avoid_: Model reasoning, intuition, narrative length

**Live Reasoning Stream（实时推理流）**:
Reasoning text emitted by the configured model provider while an analysis is running, shown for progress visibility and inspection but not treated as complete evidence or a full audit trail.
_Avoid_: Analysis trace, proof, objective evidence

**Analysis Trace（分析追踪记录）**:
The durable, locally stored provenance chain for an analysis, containing its complete snapshot, actual prompts, provider reasoning stream and raw responses, validation and retries, program overrides, and final outputs, with integrity hashes and secret redaction.
_Avoid_: Reasoning stream, chat transcript, debug text

**Analysis Trace File（分析追踪文件）**:
The human-readable JSON representation of an analysis trace, stored without application-level encryption after secrets and explicitly sensitive fields are redacted.
_Avoid_: Encrypted archive, raw unredacted log

**Trace Schema Version（追踪结构版本）**:
The immutable format identifier stored in an analysis trace file; newer applications adapt old versions in memory without rewriting the historical file.
_Avoid_: Application version, conversion timestamp

**Converted Trace Copy（转换追踪副本）**:
A newly exported trace in a newer schema that cites its source file, source hash, and conversion version while leaving the original untouched.
_Avoid_: Rewritten original, edited history

**Shareable Trace Bundle（可分享追踪包）**:
An explicitly exported copy of an analysis trace that receives additional sharing-oriented redaction and never replaces the original local trace.
_Avoid_: Original trace file, direct file upload

**Analysis Run（分析运行）**:
One immutable execution initiated by a submission, identified independently even when another run uses the same symbol, timeframe, or snapshot; it owns one analysis trace and ends as succeeded, failed, or cancelled.
_Avoid_: Mutable record, current session, overwritten retry

**Follow-up Event（追问事件）**:
An immutable user question and model response linked to one analysis run and grounded in that run's original analysis snapshot without altering its inputs or outputs.
_Avoid_: Fresh-market analysis, edited analysis, replacement conclusion

**Trace Retention Policy（追踪保留策略）**:
The user-controlled lifetime for complete analysis traces: permanent by default, or an optional number of days after which only unpinned runs may be deleted with a cleanup record.
_Avoid_: Silent cleanup, mandatory expiry

**Pinned Analysis Run（固定分析运行）**:
An analysis run explicitly exempted by the user from automatic retention cleanup.
_Avoid_: Archived file, current plan

**Reanalysis Run（重新分析运行）**:
A new analysis run created from the latest closed-bar snapshot, optionally linked to an earlier run for comparison or continuity.
_Avoid_: Follow-up, refreshed chat

**Alternative-Model Run（替代模型重跑）**:
A new analysis run that reuses an existing analysis snapshot with a different model strategy version after failure or explicit user choice, linked to but never merged into the original run.
_Avoid_: Provider failover, continued attempt, same run

**Model Comparison（模型对比）**:
A side-by-side view of separate analysis runs for the same snapshot that exposes agreements, conflicts, and provenance without voting or merging their plans.
_Avoid_: Consensus plan, ensemble decision, majority signal

**Model Confidence（模型置信度）**:
The model's uncalibrated assessment of how strongly the supplied snapshot supports its analysis conclusion or reference trading plan; it is not an empirical probability or a plan-eligibility gate.
_Avoid_: Win rate, success probability

**Calibrated Win Rate（校准胜率）**:
An empirical outcome frequency for one explicitly named outcome type, supported by defined cohorts, sufficient sample size, recorded results, and demonstrated calibration.
_Avoid_: Estimated win rate, model win rate, subjective probability

**Preliminary Replay Win Rate（初步回放胜率）**:
The primary replay win frequency for filled, path-resolved, terminal replay outcomes in one calibration cohort is shown at any sample size, always accompanied by sample size, a 95% confidence interval, replay coverage, and a low-sample warning.
_Avoid_: Calibrated win rate, expected live performance, user win rate

**Model Forecast Probability（模型预测概率）**:
An uncalibrated percentage supplied by the model for a future bar direction or market-cycle scenario; it is displayed as probability by product choice but is not a historical frequency, calibrated likelihood, plan-eligibility gate, or direction override.
_Avoid_: Calibrated probability, observed frequency, guaranteed chance

**Market Cycle Forecast（市场周期预测）**:
The model probability distribution for the market-cycle classification 20 closed bars after the analysis snapshot, evaluated with a declared classifier version.
_Avoid_: Next cycle, eventual regime, unbounded forecast

**Observed Market Cycle（观测市场周期）**:
The versioned deterministic classification of the market snapshot 20 closed bars after a market-cycle forecast, used as that forecast's evaluation label.
_Avoid_: Model hindsight, narrative label, current cycle

**Cycle Forecast Accuracy（周期预测准确率）**:
The share of evaluated market-cycle forecasts whose highest-probability class matches the declared classifier version's observed market cycle is shown at any sample size, always accompanied by sample size and classifier version; it measures agreement with that classifier, not absolute market truth.
_Avoid_: Objective truth rate, model confidence, unqualified accuracy

**Human Cycle Correction（人工周期修正）**:
An immutable reviewer label attached alongside a classifier result without rewriting the original forecast evaluation or historical classifier-based accuracy.
_Avoid_: Edited ground truth, silent relabeling

**Forecast Conflict（情景矛盾）**:
A visible disagreement between a model forecast and a reference trading plan; both remain unchanged and the conflict is left for the discretionary trader to evaluate.
_Avoid_: Safety veto, automatic no-plan, normalized result

**Forecast Evaluation（预测评估）**:
An immutable comparison created after a forecast's target bar closes, retaining the issued probability distribution, observed direction, and a proper probability score rather than only a correct-or-incorrect label.
_Avoid_: Replay outcome, model confidence, anecdotal hit

**Next-Bar Forecast Accuracy（下一棒预测准确率）**:
The share of evaluated next-bar forecasts whose highest-probability direction matches the observed bar direction is shown at any sample size, always accompanied by probability score, sample size, and strategy version.
_Avoid_: Calibrated probability, model confidence, cross-version accuracy

**Observed Bar Direction（观测棒方向）**:
The deterministic next-bar label used for forecast evaluation: neutral when the body is no more than 25% of the full range or the range is invalid, otherwise bullish for a higher close and bearish for a lower close.
_Avoid_: Model direction, visual guess, exact open-close equality

**Plan Replay Outcome（方案回放结果）**:
A hypothetical evaluation of a reference trading plan against later market data under declared deterministic fill, exit, and ambiguity rules; it is not evidence that the user traded.
_Avoid_: Actual result, realized P&L, user win rate

**Primary Replay P&L（主回放盈亏）**:
The gross hypothetical profit or loss computed in R multiples from replay fill and exit prices while treating TP1 as a full exit; it excludes fees, spread, and additional slippage, and gap-aware exits may exceed the planned reward or lose more than one R.
_Avoid_: Net return, realized P&L, account profit, blended TP1/TP2 return

**R Multiple（R 倍数）**:
A position-size-independent replay unit where one R is the absolute distance between planned entry and stop; it expresses hypothetical outcome magnitude without claiming a currency amount.
_Avoid_: Currency P&L, portfolio return

**Extended Target Hit（延伸目标命中）**:
A separate replay event recording that TP2 was reached before the stop; it does not change primary replay P&L.
_Avoid_: Primary win, blended exit

**Replay Policy Version（回放规则版本）**:
A versioned deterministic rule set governing replay entry windows, holding horizons, fills, exits, and ambiguity handling for defined timeframe and strategy categories.
_Avoid_: Model-selected evaluation, mutable backtest rules

**Strategy Version（策略版本）**:
The exact combination of model version, prompt-bundle hash, material normalization and safety-gate rules, and replay-policy version that generated and evaluated a plan.
_Avoid_: Application version, model name alone, current settings

**Calibration Cohort（校准样本组）**:
A set of comparable outcomes generated by one strategy version from one market-data provider and one price-adjustment policy; asset class, timeframe, and market structure may further segment it only when sample size supports the split.
_Avoid_: All historical runs, cross-provider statistics, mixed-adjustment statistics, pooled results

**Path Ambiguity（路径不确定）**:
A replay state where available bars show that mutually exclusive levels were reached but cannot establish their order; lower-timeframe data may resolve it, otherwise it has no win or loss label.
_Avoid_: Conservative loss, optimistic win, missing sample

**Replay Coverage（回放覆盖率）**:
The share of eligible replay samples whose trigger and exit ordering can be determined; ambiguous samples remain in this denominator even though they are excluded from win-rate calibration.
_Avoid_: Win rate, sample count
