# BaoCode AI Contributor Scoring System

[English](#english) · [简体中文](#简体中文)

---

## English

### Philosophy: Anti-Gaming by Design

BaoCode evaluates community contributions by **Value × Taste × Craftsmanship** — never by lines of code (LOC) or raw PR count.

- **Rewarded**: solving real user pain, clean architectural fit, edge-case & concurrency rigor, high-signal regression tests, focused minimal diffs, and code-level root-cause issue diagnoses.
- **Explicitly penalized**: dirty workarounds, unnecessary settings bloat, UI clutter/noise, feature envy across module boundaries, unrelated churn, and unverified AI slop.
- **Scope & Privacy**: Strictly limited to the public `baocode-dev/baocode` repository. Core maintainers (`leookun`, `kun6687`) are listed separately and excluded from community rankings. Bots are excluded. Private repositories are strictly out of scope and hard-rejected by the ledger validator.

---

### PR Scoring Formula

Each PR is scored across **5 dimensions** (`0–20` integer each, total quality `Q = 0–100`):

| Dimension | Range | What It Measures |
| --- | :---: | --- |
| `impact` | `0–20` | Real user pain solved, P0/P1 bug severity, or core capability value |
| `design` | `0–20` | Architectural cleanliness, product taste, zero dirty workarounds, zero setting bloat or UI noise |
| `craft` | `0–20` | Edge-case rigor, concurrency/lifecycle safety, cross-platform hygiene |
| `verification` | `0–20` | High-signal regression tests and `CONTRIBUTING.md` compliance |
| `scope` | `0–20` | Single-purpose minimal diff with zero unrelated churn |

#### Anchored Rubric Bands (`0–20` per Dimension)

Every dimension uses four objective anchors so contributors can see how points are earned or deducted:

| Dimension | `17–20` Benchmark | `12–16` Solid | `6–11` Needs Polish | `0–5` Unacceptable / Reject |
| --- | --- | --- | --- | --- |
| `impact` | Resolves a P0/P1 crash, leak, security flaw, or unlocks high-leverage core workflow pain. | Fixes a real, reproducible bug or delivers a scoped, accepted capability users hit regularly. | Minor polish, narrow edge case, typo, or tiny l10n tweak with limited user-facing effect. | Solves a non-problem, duplicates existing behavior, or introduces regressions outweighing benefit. |
| `design` | Idiomatic, minimal abstraction aligned with existing modules; preserves high-density, restrained UI and zero extra knobs. | Clean fit with surrounding code and native BaoCode components; minor style or naming nits only. | Adds avoidable indirection, a questionable toggle, minor UI clutter, or leaks responsibility across modules. | Relies on dirty workarounds, settings bloat, noisy/unrequested UI, stock Material/Cupertino widgets, or distorts core hot paths. |
| `craft` | Thoroughly handles nulls, error paths, cancellation, concurrency, resource disposal, and macOS/Windows/Linux differences. | Sound implementation covering the primary path and common edge cases with clean lifecycle handling. | Misses secondary edge cases, leaves subtle race/platform/encoding risks, or duplicates existing helpers. | Silent failure swallowing, unguarded races or leaks, platform breakage, or unverified generated code. |
| `verification` | Focused, high-signal regression tests fail before and pass after; full `CONTRIBUTING.md` compliance (`dart format`, `flutter analyze`, Conventional title, clean branch). | Relevant tests added/updated and checks pass; small gaps in edge-case assertions or PR description. | Weak/happy-path-only tests, missing test for a behavioral fix, or minor lint/title/branch hygiene issues. | No verification for non-trivial behavior change, weakened/deleted assertions, or fabricated/mocked-out tests. |
| `scope` | Surgical, single-purpose minimal diff; zero unrelated edits, renames, or reformatting. | Well-scoped around one task with tiny justified supporting updates (e.g., l10n keys or test fixtures). | Contains incidental cleanup, mild scope creep, or touches neighboring code beyond what the fix needs. | Grab-bag PR mixing multiple unrelated changes, broad unrequested refactors, or oversized un-split diffs. |

#### Impact Tier Multiplier (`M`)

| Tier | Multiplier (`M`) | Typical Scope |
| --- | :---: | --- |
| `trivial` | `0.25` | Typos, 1-line docs, tiny l10n fixes |
| `small` | `0.6` | Small localized bug fix or minor refinement |
| `standard` | `1.0` | Solid bug fix or well-scoped feature |
| `major` | `1.5` | High-impact capability or complex subsystem fix |
| `critical` | `2.0` | P0 crash/leak/security fix or foundational architecture |

#### Maintainer Polish Factor (`P`)

| Polish | Factor (`P`) | Meaning |
| --- | :---: | --- |
| `clean` | `1.0` | Landed cleanly without maintainer rework |
| `minor` | `0.9` | Minor maintainer formatting/nit polish |
| `major` | `0.65` | Substantial maintainer rework or superseded rewrite |

#### Final PR Points

$$\text{points} = \text{round}(Q \times M \times P,\ 1)$$

- Only `merged` PRs and `superseded` PRs carrying explicit `Co-authored-by:` credit earn points.
- Rejected `closed` PRs earn **`0`** points and do not count toward community averages (`avgQuality`, `avgDesign`, `cleanMergeRate`).

---

### Pre-Merge Taste & Quality Gate

Passing CI is necessary but never sufficient. Every PR is checked against **7 objective deduction / veto rules** before merge:

1. **Dirty workarounds & symptom masking**: Catch-and-ignore blocks, arbitrary retries/delays, hardcoded magic constants, or special-case patches that hide the root cause instead of fixing it.
2. **Settings bloat**: Adding new toggles, config keys, or preferences for behavior that should work sensibly by default or be solved structurally.
3. **UI noise & broken visual restraint**: Unrequested status badges, indicator dots, oversized cards, redundant labels, or stock Material/Cupertino widgets that break BaoCode's high-density native aesthetic.
4. **Feature envy & scope creep**: Reaching directly into another module's internals, duplicating logic across boundaries, or silently expanding a fix into unrequested behavior.
5. **Distorting core hot paths or protocols**: Bending shared rendering loops, IPC/streaming protocols, or core abstractions to accommodate a narrow edge case.
6. **Grab-bag PRs**: Bundling unrelated fixes, renames, formatting churn, or multiple independent features into one PR instead of single-purpose changes.
7. **Weakened assertions & test fabrication**: Loosening/deleting existing assertions, skipping failing tests, asserting mock wiring instead of real behavior, or submitting untested logic changes.

#### Fast-Track vs. Discuss-First Routing

- **Straight to PR**: Typos, translations, documentation, and small, obvious bug fixes (`fix(…)` title, roughly `<= 100` changed non-test lines) that stay cleanly inside the 7 rules above.
- **Discuss first (`accepted` issue required)**: Any PR adding new UI, settings/configuration, behavioral changes, refactors, new dependencies, or larger features (`> 100` lines up to the ~400-line guideline) must start with an issue and receive the `accepted` label before implementation. Un-discussed PRs and PRs hitting the veto rules above are closed without lengthy review.

---

### Accepted Community Issue Points

Community issues labelled `accepted` earn fixed points based on diagnostic depth:

| Tier | Points | Criteria |
| --- | :---: | --- |
| `issue_standard` | `5` | Clear, reproducible accepted bug report or product proposal |
| `issue_root_cause` | `12` | Code-level root-cause diagnosis (exact file/symbol/mechanism or minimal repro) that directly unlocks a fix |

---

### Contributor Tiers (Quality-Gated)

Tiers are derived deterministically from `totalPoints` **and** PR quality gates so spamming low-quality PRs can never reach `S` or `A`:

| Tier | Requirement |
| :---: | --- |
| **S** | `totalPoints >= 180` **and** `avgQuality >= 78` **and** `avgDesign >= 15` (requires `>= 1` credited PR) |
| **A** | `totalPoints >= 75` **and** `avgQuality >= 72` (requires `>= 1` credited PR) |
| **B** | `totalPoints >= 25` |
| **C** | `totalPoints > 0` |

Leaderboard tie-breaking order: `totalPoints` desc → `avgQuality` desc → `login` asc.

---

### Evaluation Process & Worked Examples

#### Dual-Blind Review Calibration

When maintainer-audited scores are calibrated for the leaderboard, BaoCode uses **Dual-Blind Review Calibration**:

1. Two independent reviewer passes (distinct model/review perspectives) inspect the same PR diff, linked tests, commit hygiene, and `CONTRIBUTING.md` compliance **without seeing each other's scores**.
2. Each pass scores all 5 dimensions (`0–20` integer) plus `tier` (`M`) and `polish` (`P`).
3. Each dimension is combined by taking the **arithmetic mean rounded to the nearest integer**, then summed to produce `Q`.
4. Final points are computed deterministically via `tool/score_contributors.mjs` using `round(Q × M × P, 1)`.
5. Audited scores (`scoringMode: "ai"` or `"manual"`) are protected from being overwritten by the automated `heuristic_pending_ai` fallback.

#### Worked Examples

**Example 1 — Clean `standard` bugfix (with Dual-Blind averaging)**

A single-purpose bugfix resolves a real crash on macOS with a regression test that fails before and passes after, zero unrelated edits, and merges with no maintainer rework (`tier = standard`, `M = 1.0`, `polish = clean`, `P = 1.0`):

| Dimension | Reviewer A | Reviewer B | Mean (Rounded) |
| --- | :---: | :---: | :---: |
| `impact` | `16` | `16` | `16` |
| `design` | `17` | `17` | `17` |
| `craft` | `15` | `17` | `16` |
| `verification` | `16` | `15` | `16` |
| `scope` | `18` | `18` | `18` |
| **Total `Q`** | `82` | `83` | **`83`** |

$$\text{points} = \text{round}(83 \times 1.0 \times 1.0,\ 1) = \mathbf{83}$$

**Example 2 — `standard` PR with minor maintainer polish**

A valid feature PR solves a real need (`standard`, `M = 1.0`), but introduces minor style drift and omits a secondary edge-case test so a maintainer applies a small follow-up commit (`polish = minor`, `P = 0.9`):

- Calibrated rubric: `impact = 14`, `design = 13`, `craft = 14`, `verification = 12`, `scope = 15` → **`Q = 68`**
- Calculation: `round(68 × 1.0 × 0.9, 1)` = **`61.2`** points
- *(Reference: if a maintainer had to substantially rewrite or supersede the PR with `polish = major` / `P = 0.65`, the same `Q = 68` would score `round(68 × 1.0 × 0.65, 1) = 44.2` points.)*

**Side-by-Side Comparison**

| Contribution | Type / State | Calculation | Points | Counts in PR Avg? |
| --- | --- | --- | ---: | :---: |
| Clean `standard` bugfix | `pr` / `merged` | `83 × 1.0 × 1.0` | **83** | Yes |
| `standard` PR, minor polish | `pr` / `merged` | `68 × 1.0 × 0.9` | **61.2** | Yes |
| Root-cause diagnosis issue | `issue` / `accepted` | Fixed (`issue_root_cause`) | **12** | N/A |
| Standard accepted issue | `issue` / `accepted` | Fixed (`issue_standard`) | **5** | N/A |
| Rejected PR (e.g., dirty workaround) | `pr` / `closed` | Rejected state | **0** | No |

---

### Real-Time Scoring Pipeline

Real-time updates run via [`.github/workflows/contributor_score.yml`](../.github/workflows/contributor_score.yml) powered by [`tool/score_contributors.mjs`](../tool/score_contributors.mjs):

1. **Triggers**:
   - `pull_request_target` (`closed` when `merged == true`)
   - `issues` (`labeled` when label is `accepted`)
   - `workflow_dispatch` (manual PR/issue scoring or full recompute)
2. **Security**:
   - Always checks out `main` (`ref: main`) — never untrusted PR code.
   - All PR/issue titles, bodies, and diffs (PR diffs bounded to 40 KB, issue bodies bounded to 16 KB) are wrapped in `<UNTRUSTED_PR_DATA>` / `<UNTRUSTED_ISSUE_DATA>` delimiters with tag neutralization and strict JSON schema validation to defeat prompt injection.
   - Hard-rejects any private repository reference or non-public repo URL.
3. **AI Scorer & Deterministic Fallback**:
   - When optional repository secrets `CONTRIBUTOR_SCORER_API_KEY` (+ optional `CONTRIBUTOR_SCORER_BASE_URL`, `CONTRIBUTOR_SCORER_MODEL`) are configured, calls an OpenAI-compatible `/chat/completions` endpoint (`scoringMode: "ai"`).
   - Without an API key (or on transient API failure), computes a conservative deterministic baseline (`scoringMode: "heuristic_pending_ai"`, `design` capped at `12`, `tier` capped at `standard`) that never crashes CI and cannot falsely unlock `S`-tier quality gates. Existing `ai` or `manual` scores are never downgraded by a heuristic run.
4. **Live Maintainer / Dual-Blind Review Calibration Upsert**:
   - Maintainers and Dual-Blind Review Calibration runs can upsert audited scores directly:
     ```bash
     node tool/score_contributors.mjs upsert --in scored_records.json
     node tool/score_contributors.mjs recompute
     ```
   - Ledger changes commit `[skip ci]` to `contributors/ledger.json` and `CONTRIBUTORS.md`; `contributors/**` is in `checks.yml`'s `paths-ignore` so Flutter CI runners are never wasted.

---

## 简体中文

### 核心理念：反刷分、重品味

BaoCode 以 **价值 × 品味 × 工程质量** 评价社区贡献，**绝不按代码行数（LOC）或 PR 数量论英雄**。

- **鼓励**：解决真实用户痛点、架构整洁有品味、边界与并发严谨、高信号回归测试、聚焦最小改动、以及直指代码根因的 Issue 诊断。
- **明确扣分**：脏补丁（dirty workaround）、不必要的设置项膨胀、UI 噪音堆砌、跨模块越权、无关代码搅动，以及未经验证的 AI 垃圾代码。
- **范围与隐私边界**：仅统计公开仓库 `baocode-dev/baocode`。核心维护者（`leookun`、`kun6687`）单独列出，不参与社区榜单排名；Bot 账号不计入。校验器硬性拦截任何私有仓库引用。

---

### PR 评分规则

每个 PR 按 **5 个维度**评分（每项 `0–20` 整数，总质量分 `Q = 0–100`）：

| 维度 | 分值 | 评审重点 |
| --- | :---: | --- |
| `impact` | `0–20` | 真实用户痛点、P0/P1 严重程度、核心能力价值 |
| `design` | `0–20` | 架构整洁度与产品品味：零脏补丁、零多余配置开关、零 UI 噪音 |
| `craft` | `0–20` | 边界处理、并发与生命周期安全、跨平台健壮性 |
| `verification` | `0–20` | 高信号回归测试覆盖度与 `CONTRIBUTING.md` 规范遵循 |
| `scope` | `0–20` | 单一目标最小化 diff，无无关格式化或附带改动 |

#### 5 维度客观分档量表（每维 `0–20` 分）

每一维均提供四档客观锚点，便于贡献者明确得分依据与扣分原因：

| 维度 | `17–20` 标杆 | `12–16` 扎实 | `6–11` 需打磨 | `0–5` 不合格 / 拒收 |
| --- | --- | --- | --- | --- |
| `impact` | 解决 P0/P1 崩溃、泄漏、安全缺陷，或打通高频核心工作流痛点。 | 修复真实可复现的 bug，或交付已获认可、用户常遇到的能力。 | 边角细节改进、错别字或微小文案调整，用户感知有限。 | 伪需求、重复已有能力，或引入大于收益的回归问题。 |
| `design` | 抽象克制地道、与现有模块严丝合缝；保持高密度克制审美，零多余开关。 | 与周围代码风格及 BaoCode 原生组件一致，仅少量命名或风格小瑕疵。 | 引入可避免的间接层、存疑开关、轻微 UI 杂乱或跨模块职责泄漏。 | 依赖脏补丁、设置项膨胀、未请求的 UI 噪音、直接堆砌原生 Material/Cupertino 控件，或扭曲核心热路径。 |
| `craft` | 严密处理空值、异常路径、取消、并发、资源释放及 macOS/Windows/Linux 平台差异。 | 主路径与常见边界处理扎实，生命周期管理清晰。 | 遗漏次要边界，残留竞态/跨平台/编码隐患，或重复实现已有工具函数。 | 静默吞异常、明显竞态或泄漏、破坏某平台运行，或提交未经校验的生成代码。 |
| `verification` | 高信号回归测试修改前失败、修改后通过；完全遵循 `CONTRIBUTING.md`（`dart format`、`flutter analyze`、规范标题、干净分支）。 | 已补充或更新相关测试且检查通过；边界断言或 PR 说明略有欠缺。 | 测试仅覆盖快乐路径、行为修复缺测试，或存在轻微格式/标题/分支卫生问题。 | 非平凡行为改动毫无验证、放宽/删除既有断言，或测试造假（只测 mock 接线）。 |
| `scope` | 手术刀式单一目标最小 diff，零无关修改、重命名或格式化。 | 围绕单个任务聚焦，仅包含少量合理的配套改动（如文案键或测试夹具）。 | 夹带顺手清理、轻度范围蔓延，或触及与当前修复无关的邻近代码。 | 大杂烩 PR（混合多个无关改动）、未经讨论的大规模重构，或超规模未拆分 diff。 |

#### 影响档位系数（`M`）

| 档位 | 系数（`M`） | 典型范围 |
| --- | :---: | --- |
| `trivial` | `0.25` | 错别字、单行文档、微小文案 |
| `small` | `0.6` | 局部小修复或轻度改进 |
| `standard` | `1.0` | 完整有效的 bug 修复或常规特性 |
| `major` | `1.5` | 高价值能力或复杂子系统修复 |
| `critical` | `2.0` | P0 崩溃/泄漏/安全修复或核心架构 |

#### 维护者打磨系数（`P`）

| 打磨档位 | 系数（`P`） | 含义 |
| --- | :---: | --- |
| `clean` | `1.0` | 干净合入，无需维护者返工 |
| `minor` | `0.9` | 维护者做少量格式/细节微调 |
| `major` | `0.65` | 维护者大幅重构/重写，或 `superseded` 代改合入 |

#### PR 最终得分

$$\text{points} = \text{round}(Q \times M \times P,\ 1)$$

- 仅 `merged` 或带 `Co-authored-by:` 署名的 `superseded` PR 得分。
- 被拒关闭（`closed`）的 PR 得 **`0`** 分，且不计入社区均值（`avgQuality`、`avgDesign`、`cleanMergeRate`）。

---

### 合入前品位与洁癖门禁

通过 CI 只是基本门槛，并非合入保证。所有 PR 在合入前还需对照以下 **7 条客观否决 / 扣分红线**：

1. **脏补丁与掩盖根因的 workaround**：靠吞异常、拍脑袋重试/延时、硬编码魔法值或特判补丁掩盖表面现象，而非修复根因。
2. **设置项膨胀**：为本该默认合理或可从结构上解决的行为，额外塞入配置开关或偏好项。
3. **UI 噪音与破坏高密度克制审美**：未经要求的状态徽章、指示灯、过大卡片、冗余文案，或用原生 Material/Cupertino 控件破坏 BaoCode 高密度克制的原生视觉体系。
4. **Feature Envy 与范围蔓延**：越权读写其他模块内部状态、跨边界复制粘贴逻辑，或在修 bug 时夹带未请求的行为变更。
5. **为边角需求扭曲核心热路径或协议**：为狭窄的极端场景改造共享渲染循环、IPC/流式协议或核心抽象。
6. **大杂烩 PR**：把多个互不相关的修复、重命名、格式化或独立特性塞进同一个 PR，违背单一目标原则。
7. **放宽断言 / 测试造假**：放宽或删除已有断言、跳过失败测试、只断言 mock 而不验证真实行为，或逻辑改动缺乏有效验证。

#### 分流规则：直提 PR vs. 先开 Issue

- **可直接提 PR**：错别字、翻译、文档，以及满足上述 7 条门禁、小而明确的 bug 修复（标题为 `fix(…)`，不含测试约 `<= 100` 行）。
- **须先讨论获 `accepted` 标签**：凡涉及新 UI、新增设置/配置、行为变更、重构、新增依赖或较大功能（超出小修复范围，原则上不超过约 400 行非测试代码），写代码前须先开 Issue，等维护者确认并打上 `accepted` 标签后再动手。未经讨论或触碰否决红线的 PR 会直接关闭，不做冗长审阅。

---

### 社区 Issue 得分

获得 `accepted` 标签的社区 Issue 按诊断价值计分：

| 档位 | 分值 | 认定标准 |
| --- | :---: | --- |
| `issue_standard` | `5` | 清晰、可复现的有效缺陷报告或产品提案 |
| `issue_root_cause` | `12` | 定位到具体代码文件/函数/机制或给出最小复现，直接解锁修复的根因级诊断 |

---

### 贡献者段位（带质量门禁）

段位由 `totalPoints` 与质量门禁共同确定性计算，**刷大量低质 PR 永远无法达到 S/A**：

| 段位 | 条件 |
| :---: | --- |
| **S** | `totalPoints >= 180` 且 `avgQuality >= 78` 且 `avgDesign >= 15`（须至少有 `1` 个计分 PR） |
| **A** | `totalPoints >= 75` 且 `avgQuality >= 72`（须至少有 `1` 个计分 PR） |
| **B** | `totalPoints >= 25` |
| **C** | `totalPoints > 0` |

排序规则：`totalPoints` 降序 → `avgQuality` 降序 → `login` 升序。

---

### 双盲评阅流程与计算示例

#### 双盲评审校准（Dual-Blind Review Calibration）

维护期对社区贡献执行校准评分时，采用 **双盲评审校准** 流程：

1. 两路独立模型/评阅视角在**互不可见对方打分**的前提下，盲评同一份 PR diff、关联测试、提交卫生与 `CONTRIBUTING.md` 规范符合度。
2. 每路独立给出 5 个维度整数分（`0–20`），以及影响档位 `tier`（`M`）和打磨档位 `polish`（`P`）。
3. 5 个维度分别取两路**算术均值并四舍五入为整数**，相加得到总质量分 `Q`。
4. 最终得分由 `tool/score_contributors.mjs` 按 `round(Q × M × P, 1)` 确定性计算。
5. 经审校准的评分记录（`scoringMode: "ai"` 或 `"manual"`）受保护，不会被自动降级的 `heuristic_pending_ai` 基线覆盖。

#### 计算示例

**示例 1 — 干净的 `standard` bugfix（含双盲均值计算）**

一个单一目标的 bugfix 修复了 macOS 上的真实崩溃，附带修改前失败、修改后通过的回归测试，零无关改动，维护者直接干净合入（`tier = standard` / `M = 1.0`，`polish = clean` / `P = 1.0`）：

| 维度 | 评阅视角 A | 评阅视角 B | 均值（四舍五入） |
| --- | :---: | :---: | :---: |
| `impact` | `16` | `16` | `16` |
| `design` | `17` | `17` | `17` |
| `craft` | `15` | `17` | `16` |
| `verification` | `16` | `15` | `16` |
| `scope` | `18` | `18` | `18` |
| **总分 `Q`** | `82` | `83` | **`83`** |

$$\text{points} = \text{round}(83 \times 1.0 \times 1.0,\ 1) = \mathbf{83}$$

**示例 2 — 需少量维护者微调的 `standard` / `minor` PR**

一个有效特性 PR 解决了真实需求（`standard` / `M = 1.0`），但存在轻微风格偏差且缺少一个次要边界测试，由维护者补了少量微调提交（`polish = minor` / `P = 0.9`）：

- 校准分项：`impact = 14`、`design = 13`、`craft = 14`、`verification = 12`、`scope = 15` → **`Q = 68`**
- 计算：`round(68 × 1.0 × 0.9, 1)` = **`61.2`** 分
- *（对照参考：若维护者需大幅重构或以 `superseded` 方式代改合入，即 `polish = major` / `P = 0.65`，同等 `Q = 68` 得 `round(68 × 1.0 × 0.65, 1) = 44.2` 分。）*

**横向对照表**

| 贡献示例 | 类型 / 状态 | 计算式 | 得分 | 计入 PR 均值？ |
| --- | --- | --- | ---: | :---: |
| 干净 `standard` bugfix | `pr` / `merged` | `83 × 1.0 × 1.0` | **83** | 是 |
| `standard` PR，少量微调 | `pr` / `merged` | `68 × 1.0 × 0.9` | **61.2** | 是 |
| 根因诊断 Issue | `issue` / `accepted` | 固定分（`issue_root_cause`） | **12** | 不适用 |
| 常规已采纳 Issue | `issue` / `accepted` | 固定分（`issue_standard`） | **5** | 不适用 |
| 被拒关闭 PR（如脏补丁） | `pr` / `closed` | 拒收状态 | **0** | 否 |

---

### 实时评分与增量更新

- **GitHub Action 自动触发**：[`.github/workflows/contributor_score.yml`](../.github/workflows/contributor_score.yml) 在 PR 合入（`pull_request_target` + `merged == true`）和 Issue 被标记 `accepted` 时自动运行，始终只检出 `main` 分支，不执行 PR 代码。
- **防 Prompt 注入**：PR 标题、正文与截断至 40 KB 的 diff（以及截断至 16 KB 的 Issue 正文）全部包裹在 `<UNTRUSTED_PR_DATA>` / `<UNTRUSTED_ISSUE_DATA>` 隔离边界中，响应经严格 JSON Schema 校验。
- **可选 AI + 确定性降级**：配置 `CONTRIBUTOR_SCORER_API_KEY`（及可选 `CONTRIBUTOR_SCORER_BASE_URL` / `CONTRIBUTOR_SCORER_MODEL`）即启用 OpenAI 兼容模型实时评分；未配置或网络异常时自动降级为保守的确定性基线（`heuristic_pending_ai`，`design` 上限 `12`、`tier` 上限 `standard`），绝不阻塞 CI，也不会覆盖已有的 `ai` / `manual` 评分。
- **双盲评审校准覆盖更新**：维护者或双盲评审校准流程可通过 `node tool/score_contributors.mjs upsert --in <records.json>` 与 `node tool/score_contributors.mjs recompute` 写入经审精确评分并重算 `contributors/ledger.json` 与 `CONTRIBUTORS.md`。
