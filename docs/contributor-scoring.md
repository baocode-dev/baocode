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
- Rejected `closed` PRs earn **`0`** points and do not count toward community averages.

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
| **S** | `totalPoints >= 180` **and** `avgQuality >= 78` **and** `avgDesign >= 15` |
| **A** | `totalPoints >= 75` **and** `avgQuality >= 72` |
| **B** | `totalPoints >= 25` |
| **C** | `totalPoints > 0` |

Leaderboard tie-breaking order: `totalPoints` desc → `avgQuality` desc → `login` asc.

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
   - Without an API key (or on transient API failure), computes a conservative deterministic baseline (`scoringMode: "heuristic_pending_ai"`) that never crashes CI and cannot falsely unlock `S`-tier quality gates.
4. **Live Maintainer / Dual-Review Upsert**:
   - Maintainers and `bc-orch` dual-review workflows can upsert audited scores directly:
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

#### 影响档位系数（`M`）

- `trivial = 0.25`（错别字、单行文档、微小文案）
- `small = 0.6`（局部小修复或轻度改进）
- `standard = 1.0`（完整有效的 bug 修复或常规特性）
- `major = 1.5`（高价值能力或复杂子系统修复）
- `critical = 2.0`（P0 崩溃/泄漏/安全修复或核心架构）

#### 维护者打磨系数（`P`）

- `clean = 1.0`（干净合入，无需维护者返工）
- `minor = 0.9`（维护者做少量格式/细节微调）
- `major = 0.65`（维护者大幅重构/重写，或 `superseded` 代改合入）

#### PR 最终得分

$$\text{points} = \text{round}(Q \times M \times P,\ 1)$$

- 仅 `merged` 或带 `Co-authored-by:` 署名的 `superseded` PR 得分；被拒关闭（`closed`）的 PR 得 **`0`** 分且不计入均值。

---

### 社区 Issue 得分

获得 `accepted` 标签的社区 Issue 按诊断价值计分：

- `issue_standard = 5`：清晰、可复现的有效缺陷报告或产品提案。
- `issue_root_cause = 12`：定位到具体代码文件/函数/机制或给出最小复现，直接解锁修复的根因级诊断。

---

### 贡献者段位（带质量门禁）

段位由 `totalPoints` 与质量门禁共同确定性计算，**刷大量低质 PR 永远无法达到 S/A**：

| 段位 | 条件 |
| :---: | --- |
| **S** | `totalPoints >= 180` 且 `avgQuality >= 78` 且 `avgDesign >= 15` |
| **A** | `totalPoints >= 75` 且 `avgQuality >= 72` |
| **B** | `totalPoints >= 25` |
| **C** | `totalPoints > 0` |

排序规则：`totalPoints` 降序 → `avgQuality` 降序 → `login` 升序。

---

### 实时评分与增量更新

- **GitHub Action 自动触发**：`.github/workflows/contributor_score.yml` 在 PR 合入（`pull_request_target` + `merged == true`）和 Issue 被标记 `accepted` 时自动运行，始终只检出 `main` 分支，不执行 PR 代码。
- **防 Prompt 注入**：PR 标题、正文与截断至 40 KB 的 diff（以及截断至 16 KB 的 Issue 正文）全部包裹在 `<UNTRUSTED_PR_DATA>` / `<UNTRUSTED_ISSUE_DATA>` 隔离边界中，响应经严格 JSON Schema 校验。
- **可选 AI + 确定性降级**：配置 `CONTRIBUTOR_SCORER_API_KEY`（及可选 `CONTRIBUTOR_SCORER_BASE_URL` / `CONTRIBUTOR_SCORER_MODEL`）即启用 OpenAI 兼容模型实时评分；未配置或网络异常时自动降级为保守的确定性基线（`heuristic_pending_ai`），绝不阻塞 CI。
- **双盲复核覆盖（`bc-orch`）**：维护者或双盲审查流水线可随时通过 `node tool/score_contributors.mjs upsert --in <records.json>` 覆盖更新精确评分并重算 `contributors/ledger.json` 与 `CONTRIBUTORS.md`。
