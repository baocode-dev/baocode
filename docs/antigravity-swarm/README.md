# Antigravity 蜂群模式：全部交付结果

此目录收录本次功能的原始需求、中文 PR 说明、全部正式截图、动画和验证证据。
程序、测试、样例驱动及性能脚本随同一分支提交；无需依赖开发者本机目录查看结果。

## 文档

- [完整中文 PR 说明](PR.md)
- [最初提示词、后续要求与验收对照](requirements.md)
- [使用方法与复现命令](../antigravity-swarm.md)
- [理论、协议、数据路径和外部参考](../antigravity-swarm-design.md)
- [验证记录与能力边界](../antigravity-swarm-validation.md)

## 已验证结果

| 项目 | 结果 | 原始证据 |
| --- | --- | --- |
| 功能定向测试 | 147 项通过、2 项按配置跳过；未运行全量套件 | [测试日志](evidence/related-tests.txt) |
| 图形详情补充验证 | 14 项通过 | [补充日志](evidence/graph-detail-tests.txt) |
| 合入上游 `8259512a` 后兼容验证 | 112 项通过、1 项按配置跳过；属于相关子集复跑，不与 147 项相加 | [发布前日志](evidence/upstream-merge-tests.txt) |
| 静态分析 | 无问题 | [分析输出](evidence/analysis.txt) |
| 真实 Antigravity 1.5.25 | 三个独立工蜂会话、同一工蜂两轮复用、工蜂创建辅助工蜂、原生 fork | [原生摘要](evidence/native-smoke.json) · [测试日志](evidence/native-test.txt) |
| 实际 Windows 应用 | 19 项交互检查全部通过、0 个渲染错误 | [桌面结果](evidence/windows-smoke.json) |
| 截图 | 34 个 PNG，包含完整窗口和可见面板裁图 | [中文清单](evidence/screenshot-manifest.json) |
| 动画 | GIF、720×236、12 帧、6 秒 | [GIF 文件](screenshots/zh-dark-replay.gif) · [格式检查](evidence/gif-inspection.json) |
| 回放性能 | 10000 条留言、32 个工蜂、200 个历史位置；3549.625 ms → 387.983 ms，约 9.1 倍 | [基准结果](evidence/timeline-benchmark.json) |
| 增量追加 | JSON 重新解析后追加 10 条，仅索引新增 10 条；耗时 6.586 ms | [同一基准结果](evidence/timeline-benchmark.json) |

测试、基准和模型用量分别解释：性能是本机合成场景的测量，不是模型生成速度；缓存
读取数字证明原生记录报告了缓存，不是去重账单总量或节省比例。模型 ID、协议字段
和程序原始日志保留原样，所有说明文字使用中文。

## 全部截图（34 张）

截图来自真正启动的 `BaoCodeApp`，由指针事件操作。会话内容是公开样例数据；截图
不会冒充付费模型实测。面板图从同一帧按可见区域裁出，同时保留原始完整窗口。

| 画面 | 深色完整窗口 | 深色面板 | 浅色完整窗口 | 浅色面板 |
| --- | --- | --- | --- | --- |
| 打开前的完整应用 | [查看](screenshots/zh-dark-00-full-app.png) | — | [查看](screenshots/zh-light-00-full-app.png) | — |
| 概览与主题任务 | [查看](screenshots/zh-dark-01-overview.png) | [查看](screenshots/zh-dark-01-overview-pane.png) | [查看](screenshots/zh-light-01-overview.png) | [查看](screenshots/zh-light-01-overview-pane.png) |
| Markdown 讨论板 | [查看](screenshots/zh-dark-02-board.png) | [查看](screenshots/zh-dark-02-board-pane.png) | [查看](screenshots/zh-light-02-board.png) | [查看](screenshots/zh-light-02-board-pane.png) |
| 当前与已退出成员 | [查看](screenshots/zh-dark-03-members.png) | [查看](screenshots/zh-dark-03-members-pane.png) | [查看](screenshots/zh-light-03-members.png) | [查看](screenshots/zh-light-03-members-pane.png) |
| 蜂巢与工蜂连线 | [查看](screenshots/zh-dark-04-graph-plan.png) | [查看](screenshots/zh-dark-04-graph-plan-pane.png) | [查看](screenshots/zh-light-04-graph-plan.png) | [查看](screenshots/zh-light-04-graph-plan-pane.png) |
| 选择与详情展开 | [查看](screenshots/zh-dark-04b-thread-details.png) | [查看](screenshots/zh-dark-04b-thread-details-pane.png) | [查看](screenshots/zh-light-04b-thread-details.png) | [查看](screenshots/zh-light-04b-thread-details-pane.png) |
| 提及关系图 | [查看](screenshots/zh-dark-05-graph-mentions.png) | [查看](screenshots/zh-dark-05-graph-mentions-pane.png) | [查看](screenshots/zh-light-05-graph-mentions.png) | [查看](screenshots/zh-light-05-graph-mentions-pane.png) |
| 正在历史回放 | [查看](screenshots/zh-dark-06-graph-playback.png) | [查看](screenshots/zh-dark-06-graph-playback-pane.png) | [查看](screenshots/zh-light-06-graph-playback.png) | [查看](screenshots/zh-light-06-graph-playback-pane.png) |
| 返回首个回放位置 | [查看](screenshots/zh-dark-07-graph-first.png) | [查看](screenshots/zh-dark-07-graph-first-pane.png) | [查看](screenshots/zh-light-07-graph-first.png) | [查看](screenshots/zh-light-07-graph-first-pane.png) |

另保留 `zh-dark-full-app.png` 和 `zh-dark-selected-member.png` 两个早期文档链接别名，
它们不是额外截图，不重复计入上述 34 张。

## 关键画面预览

### 概览

![概览与任务主题](screenshots/zh-dark-01-overview-pane.png)

### 蜂巢与实际工蜂

![蜂巢、成员和协作连线](screenshots/zh-dark-04-graph-plan-pane.png)

### 提及关系

![提及图与过滤控件](screenshots/zh-dark-05-graph-mentions-pane.png)

### 动画

![实际导出的蜂群回放](screenshots/zh-dark-replay.gif)

## 源码与复现入口

- 原生适配：仓库内 `packages/bao_remote/lib/src/acp/` 的蜂群模型、监听器与协调策略。
- 回放索引和导出：`lib/swarm/`。
- 面板和图形：`lib/chat/panels/swarm_pane.dart`、`swarm_graph_view.dart`。
- 完整桌面样例：`tool/swarm_smoke.dart`。
- 可重复性能基准：`tool/swarm_benchmark.dart`。
- 相关测试命令：[使用说明](../antigravity-swarm.md#复现测试)。
