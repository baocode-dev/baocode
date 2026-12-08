# Antigravity 蜂群模式：原生协作、上下文复用与可视化回放

## 解决的问题

此前 Antigravity 的蜂群活动主要以子智能体卡片呈现，缺少集中查看任务、讨论、成员、
父子关系和历史协作过程的界面。本次在原生 Antigravity 协议和工蜂会话之上增加完整
蜂群面板，并优化回放索引、上下文来源与用量归属。

用户输入 `/swarm` 后，可在同一会话侧栏查看 **概览、讨论板、成员、关系图**；点击
工蜂进入它原有的会话。蜂巢图展示主题内的实际工蜂和协作连线，提及图展示有向关系、
次数与等待信号。支持历史定位、匀速／时间间隔回放、倍速、筛选和可取消的 GIF 导出。
界面使用 BaoCode 的主题系统，深浅两种主题都经过实际桌面验证。

**主要验证结果：147 项相关测试通过、2 项按配置跳过；真实原生蜂群验证通过；桌面
19 项交互检查全部通过、0 个渲染错误；全部 34 张截图与 12 帧 GIF 随分支提供。**
没有运行仓库全量测试。

发布前已合入最新上游 `8259512a`（计划模式编辑审批及失败／拒绝展示），合并无冲突。
针对受影响的传输、步骤展示、蜂群策略、原生解析和会话入口追加复跑：**112 项通过、
1 项真实模型测试默认跳过**。这是相关子集的兼容验证，不与原 147 项重复累计。
[发布前测试日志](https://github.com/cniu6/baocode/blob/feat/antigravity-swarm/docs/antigravity-swarm/evidence/upstream-merge-tests.txt)。

## 原始需求与补充要求

以下保留用户原文；仅把本机绝对路径规范化为 `<Antigravity 内置技能目录>`，把图片
附件标注为“参考图 1–6”。原始需求与逐项验收另见[需求文档](https://github.com/cniu6/baocode/blob/feat/antigravity-swarm/docs/antigravity-swarm/requirements.md)。

<details>
<summary>展开：最初的功能、模型／模式、多轮、参考资料和交付要求</summary>

> 那么先不管他那边了，最新版最新拉取到 做一下【Antigravity】的【蜂群模式】，你可以学一下/swarm
>
> (预览版，额度消耗较高)运行多智能体蜂群:多个智能体在各自会话中并行处理同一任务，并通过共享留言板协作。适用于可拆分为并行子
> 任务或需要交叉复核的工作。
>
> `<Antigravity 内置技能目录>` 学习一下。 [参考图 1] [参考图 2] [参考图 3] [参考图 4] [参考图 5] [参考图 6]
>
> （自己自动设置子工蜂的模型/模式）（支持多轮，多层次调用以及缓存复用）
>
> `@<Antigravity 内置技能目录>/native_swarm/`
> `@<Antigravity 内置技能目录>/swarm_monitor/`
> `@<Antigravity 内置技能目录>/swarm_narrator/`
> `@<Antigravity 内置技能目录>/swarm_pane/`
>
> 你把相关测试结果都做出出来看看，截图（方便pr提交样例，所以你都要做。新创建一个weorktree对不对。直接把新worktree1提交就行了。作为新分支就不会需要分文件夹了。）

</details>

<details>
<summary>展开：后续要求继续对照参考图、优化核心并查证理论依据</summary>

> 不对，你做的按照要求对比，差很多。所以你还有很多要改的细节。以及内部核心都还没有优化吧，你都给我好好优化优化，以及分析原理和上下文去查看参考文献等都去实现一下，

据此补齐了主题内全部工蜂、实际协作连线、Markdown 讨论板、退出成员折叠、速度及
时间间隔回放和 GIF 导出，同时增加了增量回放索引、元数据更新、原生 fork 来源、
继承调用排重和固定长度用量指纹。

</details>

<details>
<summary>展开：本次发布要求</summary>

> 提交推送上游pr、包含完整介绍，理论，和我当时发给你得提示词要求。以及把你做出来的结果都给我，全程中文，包括引用外部文章什么的。
>
> 然后把我提交上游pr的一个链接和简要4-6个字的列出来我通过微信发给作者

说明、需求、原理和引用摘要均为中文；模型 ID、协议标识和原始程序日志不翻译，以
保留可复现性。

</details>

## 功能与参考图对应

| 参考页面／要求 | 本次结果 |
| --- | --- |
| 概览 | 紧凑文字标签、目标卡、可展开的完成摘要、按结果组织的主题卡、进度与工蜂详情 |
| 讨论板 | 正序留言、头像、发送者到接收者、序号和时间、Markdown／代码、搜索、频道与成员筛选、引用跳转 |
| 成员 | 当前和已退出分组、折叠、模型、职责与活动，展开后显示父级、上下文来源及原生报告的模式信息 |
| 蜂巢图 | 协调者居中，主题六边形包含实际归属工蜂；每个工蜂独立命中、可打开会话，并显示协作连线 |
| 选择详情 | 选中主题或工蜂查看进度、所属任务和会话入口；可关闭详情；历史帧不套用未来完成状态 |
| 提及图 | 有向／双向连线、次数、等待信号、`@all` 展开和不活跃成员筛选 |
| 历史与导出 | 按真实留言序号定位；倍速及匀速／时间间隔回放；隐藏时停止播放；真实 GIF 保存、进度与取消 |
| 多轮与多层 | 复用已有等待工蜂；子工蜂通过原生工具创建辅助工蜂；创建者与 fork 上下文来源分开记录 |

## 实现机制与理论依据

### 1. 原生执行、协议接入和界面投影分工

独立会话、工蜂创建／终止、共享讨论板、定向唤醒和模型切换仍由 Antigravity 原生
运行时负责。BaoCode 通过 ACP、成员表和会话记录接入，不另造假的执行结果。

```mermaid
flowchart LR
  用户["用户 /swarm 任务"] --> 协调者["原生协调者会话"]
  协调者 --> 模型["原生模型目录与额度"]
  协调者 --> 工蜂["工蜂独立会话"]
  工蜂 --> 辅助["辅助工蜂与上下文 fork"]
  工蜂 <--> 讨论板["共享 board.jsonl"]
  辅助 <--> 讨论板
  讨论板 --> 监听["增量 SwarmWatcher"]
  成员计划["members.json / plan.json"] --> 监听
  调用记录["工蜂 transcript"] --> 监听
  监听 --> 索引["SwarmTimeline 索引"]
  索引 --> 界面["概览、讨论板、成员、关系图"]
  调用记录 --> 计量["逐调用模型与上下文来源核对"]
```

### 2. 自动选模与权限模式

协调者先查询原生 `swarm models` 的模型和额度，再按任务选择工蜂，通过原生
`add{model}` 或 `model{name,model}` 应用，并由原生状态确认。明确的用户模型约束
优先；较小任务和复杂实现可选择不同的可用模型／思考强度选项。

**不会把协调者的 ACP 配置误认为已传播到所有工蜂。** 本机 CLI 1.5.25 的成员表
没有独立的 worker mode/effort 字段，因此这部分没有声称已经设置成功。当前实现
只使用工具实际公布的参数，保持已有权限，不自动开启绕过审批或全部批准。

### 3. 多轮、多层与上下文复用

后续工作优先定向唤醒已有工蜂，而非不断创建新会话。新辅助工蜂需要已有决策和工具
上下文时，使用原生 `fork`。实际创建关系来自 `added_by`，上下文来源来自创建者
会话中的结构化工具参数，二者交叉核对。

例如实测中：`one-reader` 创建 `context-checker`，同时传入 `fork: coordinator`。
因此辅助工蜂的父级是 `one-reader`，上下文来源是 `coordinator`。

协调策略每个原生上下文注入一次，普通消息复用已有历史；显式 `/swarm`、恢复或
压缩后刷新。等待使用原生 `swarm_wait` 和已经读到的最高序号，只唤醒下一个需要
行动的成员，减少无意义广播与重复上下文。

### 4. 完成判定、增量索引与历史回放

完成状态来自工蜂自己的 `[done]`／`[stall]` 前缀报告。退出不等于完成，正文引用
不等于报告，重新派工意味着新一轮。每个工蜂计数一次，未分组任务归入“其他”。

`SwarmTimeline` 保存成员事件和每对成员的累计提及索引，通过二分查找定位帧，最多
缓存 24 帧。对象经 JSON 重新构造后也可以复用已处理前缀；状态、模型等元数据单独
刷新不会重扫全部历史。真实序号有间隔时只播放存在的留言，不产生大量空帧。

### 5. 缓存读取与用量正确性

fork 会复制历史，复制的旧模型记录不能直接当作辅助工蜂新产生的账单。只有能与
真实 fork 来源在创建前的调用完整匹配时，才排除继承记录；新工蜂自己产生的调用
仍计入，包括首次观察它之前已经完成的新调用。

用量优先采用调用自身模型，再回退到原生已应用模型。调用指纹保存固定长度 SHA-256
摘要，不长期保留文件内容等完整工具参数。来源指纹缓存有界，不把缓存读取总和
宣传成确定的费用节省或下一次命中保证。

### 6. 导出与界面生命周期

GIF 从实际图形捕获，限制帧数和分辨率，量化／压缩在后台 isolate 中执行。导出使用
独立固定快照；收到实时追加、截短或替换时不会混帧，结束后按序号恢复位置，并恢复
原先的实时跟随。取消、隐藏和减少动画都有相应处理。

## 性能结果

场景：10000 条留言、32 个工蜂、200 个历史回放位置。

| 测量项 | 旧全量扫描 | 新索引 |
| --- | ---: | ---: |
| 总耗时 | 3549.625 ms | 387.983 ms，包含首次构建 |
| 首次构建 | 每帧重复处理 | 176.968 ms |
| 200 个位置回放 | 包含在总耗时内 | 211.015 ms |
| 任务统计合计 | 6400 | 6400 |
| 连线统计合计 | 177412 | 177412 |

本机该合成场景约改善 **9.1 倍**。经 JSON 重新解析后追加 10 条留言，只索引新增
10 条，耗时 6.586 ms。它不代表模型生成速度，也不是对任意设备的性能承诺。

[查看原始性能数据](https://github.com/cniu6/baocode/blob/feat/antigravity-swarm/docs/antigravity-swarm/evidence/timeline-benchmark.json)

## 测试与真实运行证据

| 检查 | 结果 |
| --- | --- |
| 功能定向测试 | 147 项通过、2 项按配置跳过；遵守仓库要求，未跑全量套件 |
| 图形详情补充验证 | 14 项通过 |
| 静态分析 | 无问题 |
| 原生 CLI | Antigravity 1.5.25，临时工作区和独立会话记录目录 |
| 真实协作 | 3 个独立工蜂会话，`one-reader` 完成两轮，自己创建辅助工蜂并成功 fork |
| 最终原生记录 | 10 条留言、40 次快照更新，约 144 秒，验证通过 |
| 模型选择 | 协调者 `gemini-4-neon-low`，原生自动选择工蜂 `claude-sonnet-5-5-low` |
| 实际桌面 | 19 项交互检查通过、0 个渲染错误 |
| 截图与动画 | 34 张 PNG；GIF 720×236、12 帧、6 秒 |
| 构建环境 | Windows 11、Flutter 3.47.5、Dart 3.13.4、实际 Rust/MSVC 原生构建 |

记录中的缓存读取字段合计 443314 tokens，可能包含已复制历史；它证明存在原生缓存
读取报告，**不是去重账单总量、确定节省额度或缓存命中保证**。

[完整验证记录](https://github.com/cniu6/baocode/blob/feat/antigravity-swarm/docs/antigravity-swarm-validation.md) ·
[测试日志](https://github.com/cniu6/baocode/blob/feat/antigravity-swarm/docs/antigravity-swarm/evidence/related-tests.txt) ·
[真实原生摘要](https://github.com/cniu6/baocode/blob/feat/antigravity-swarm/docs/antigravity-swarm/evidence/native-smoke.json) ·
[全部结果索引](https://github.com/cniu6/baocode/blob/feat/antigravity-swarm/docs/antigravity-swarm/README.md)

## 结果截图与动画

以下图片来自实际 Windows 应用中的公开演示数据，**与上面的真实模型调用验证分开**。
完整窗口和面板裁图均已保存；[全部 34 张截图入口](https://github.com/cniu6/baocode/blob/feat/antigravity-swarm/docs/antigravity-swarm/README.md#全部截图34-张)。

<details>
<summary>概览与任务主题</summary>

![蜂群概览](https://raw.githubusercontent.com/cniu6/baocode/feat/antigravity-swarm/docs/antigravity-swarm/screenshots/zh-dark-01-overview-pane.png)

</details>

<details>
<summary>Markdown 讨论板</summary>

![共享讨论板](https://raw.githubusercontent.com/cniu6/baocode/feat/antigravity-swarm/docs/antigravity-swarm/screenshots/zh-dark-02-board-pane.png)

</details>

<details>
<summary>成员与退出分组</summary>

![蜂群成员](https://raw.githubusercontent.com/cniu6/baocode/feat/antigravity-swarm/docs/antigravity-swarm/screenshots/zh-dark-03-members-pane.png)

</details>

<details>
<summary>蜂巢、实际工蜂与协作连线</summary>

![蜂巢回放](https://raw.githubusercontent.com/cniu6/baocode/feat/antigravity-swarm/docs/antigravity-swarm/screenshots/zh-dark-04-graph-plan-pane.png)

</details>

<details>
<summary>选中成员与详情入口</summary>

![工蜂详情](https://raw.githubusercontent.com/cniu6/baocode/feat/antigravity-swarm/docs/antigravity-swarm/screenshots/zh-dark-selected-member.png)

</details>

<details>
<summary>提及关系图</summary>

![提及关系图](https://raw.githubusercontent.com/cniu6/baocode/feat/antigravity-swarm/docs/antigravity-swarm/screenshots/zh-dark-05-graph-mentions-pane.png)

</details>

<details>
<summary>浅色主题与完整应用</summary>

![浅色概览](https://raw.githubusercontent.com/cniu6/baocode/feat/antigravity-swarm/docs/antigravity-swarm/screenshots/zh-light-01-overview-pane.png)

![完整应用](https://raw.githubusercontent.com/cniu6/baocode/feat/antigravity-swarm/docs/antigravity-swarm/screenshots/zh-dark-full-app.png)

</details>

<details>
<summary>实际导出的多帧 GIF</summary>

![蜂群动画回放](https://raw.githubusercontent.com/cniu6/baocode/feat/antigravity-swarm/docs/antigravity-swarm/screenshots/zh-dark-replay.gif)

</details>

## 外部资料与中文引用说明

以下是对官方资料的中文转述，不是伪称官方中文原文，也没有把官方未承诺的能力当作
已实现保证。

| 来源 | 与本 PR 有关的结论 | 不能据此推出的结论 |
| --- | --- | --- |
| [Google：原生蜂群](https://antigravity.google/docs/swarm/) | 工蜂有独立会话、共享讨论板、定向提及与等待；默认模型及切换有原生约束 | 不能推出任意模型／模式参数都受支持 |
| [Google：CLI 会话管理](https://antigravity.google/docs/cli/conversations/) | 恢复保留会话；fork 复制上下文；会话分叉与 Git 工作区隔离不同 | 不能推出 fork 自带独立检出或共享计费缓存保证 |
| [ACP：会话配置选项](https://agentclientprotocol.com/protocol/session-config-options) | `session/set_config_option` 作用于指定 `sessionId`；当前值及变更通过完整配置响应／通知体现 | 不能推出协调者设置自动传播到其他工蜂会话 |
| [Google：上下文缓存](https://aistudio.google.com/docs/caching) | 缓存与共同前缀、调用参数和实际用量元数据有关；保留和命中有条件 | 不能把复制历史、相同会话名或预热等同于确定缓存收益 |
| 用户指定的四份本地技能 | 补充原生工具、公共简报、分组、监控和新版概览计划的具体行为 | 它们是功能参考，不覆盖用户授权或替代运行时协议 |

更完整的数据流、完成判定、指纹排重、索引复杂度及验证方法见
[中文设计说明](https://github.com/cniu6/baocode/blob/feat/antigravity-swarm/docs/antigravity-swarm-design.md)。

## 审阅重点与边界

- 独立工蜂模式／思考强度参数受原生 CLI 能力限制；本次实测的独立字段为空，未冒称已应用。
- 缓存计量与成本节省分开；回放性能改善与模型响应速度分开。
- 历史回放有当时留言证据，但当前任务计划不是完整的版本化历史计划。
- 原工作区的未提交改动没有带入本分支，依赖锁文件保持主线版本。
- 上游贡献文档目前写明不再接受公开代码贡献。本次按用户要求提交完整功能与验证材料，
  是否接收由维护者决定；没有绕过仓库规则或隐藏未验证能力。
