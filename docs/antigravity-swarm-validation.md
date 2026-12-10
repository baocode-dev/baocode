# Antigravity 蜂群模式验证记录

基于主线 `4669319f`，开发分支为 `feat/antigravity-swarm`。本次实现位于独立
worktree，原工作区的未提交修改没有迁移到此分支。

## 已验证的运行行为

原生 CLI：Antigravity `1.5.25`。在临时项目与独立 brain 目录中使用两个只读文本
文件，实测完成以下链路：

| 检查 | 实测证据 |
| --- | --- |
| 原生模型发现与自动选模 | 协调者调用 `swarm models`，通过原生 `add{model}` 选择工蜂模型 |
| 独立工蜂会话 | 3 个不同的工蜂 conversation ID：两个读者及一个辅助工蜂 |
| 多轮复用 | `one-reader` 在同一会话中完成两轮，有定向重新派工和两次完成报告 |
| 多层调用 | `one-reader` 自己调用 `swarm add` 创建 `context-checker` |
| 原生上下文 fork | 创建辅助工蜂时传入 `fork: coordinator`，辅助工蜂实际返回完成报告 |
| 原生父级 | 真实 roster 使用 `added_by: one-reader`，现已兼容解析 |
| 缓存观测 | 工蜂加载步骤记录中存在 `cacheReadTokens`，不是估算缓存命中 |
| 清理 | 协调者终止本次创建的工蜂并发布完成报告；最终验证共 10 条留言 |

协调者使用 `gemini-4-neon-low`，实测自动选择的工蜂模型为
`claude-sonnet-5-5-low`。这不是代码中的固定模型策略：每次均以原生模型列表和
额度为准，用户指定的模型仍优先。

已提交的最终原生验证中，加载步骤的缓存读取字段合计为 **443314 tokens**，
共 3 个独立工蜂会话、10 条留言和 40 次快照更新。fork 后的
记录可能包含继承历史；该值仅证明原生记录报告了缓存读取，**不是去重后的账单
用量、节省比例或对下一次调用的命中保证**。最终验证耗时约 144 秒。

本次 CLI 的 roster 没有独立的 worker mode/effort 字段，因此没有声称已经为每个
工蜂设置权限模式。模型 ID 中的 `low` 来自原生模型选项，不能当成额外的权限授权。

## 核心优化

- 新增增量 `SwarmTimeline`：每成员的派工/完成/回复索引、每对成员的累计提及索引、
  二分定位与最多 24 帧 LRU，JSON 重建的快照也能复用已处理前缀。
- `SwarmWatcher` 修正 applied model 用量归属，并在父级、fork、频道等元数据单独改变时
  发出更新；保留原有增量文件读取与后台解析路径。
- fork 来源由真正创建者 transcript 的结构化 `swarm add` 加上 roster 的 `added_by`
  交叉确认；显式原生字段优先，fork 不会变成父级。
- 用量排重比较真实 fork 来源在创建前的调用指纹，不再把第一次看到工蜂时的全部记录
  丢弃。指纹为固定长度 SHA-256，避免长期保留完整工具参数和文件写入内容。
- GIF 导出固定一份独立快照，结束后按 seq 恢复位置；导出时收到截短或替换的快照不会
  混帧或越界，也不会使原先的实时跟随永久停住。

机制、协议依据和参考文献详见 [设计说明](antigravity-swarm-design.md)。

## 发布前同步上游与兼容验证

2026-12-09 发布前已合入上游 `8259512a`（Antigravity 计划模式编辑审批及失败／拒绝
状态展示）。合并无冲突，保留上游权限行为与本分支蜂群逻辑。重新生成本地化并复跑
权限传输、步骤展示、蜂群策略、原生解析和会话入口五个相关测试文件：
**112 项通过、1 项真实模型测试按配置跳过**。原生模型验证已在本页单独报告，不因
这个默认跳过而声称再次运行付费调用。

[发布前兼容测试日志](antigravity-swarm/evidence/upstream-merge-tests.txt)。此数字是
受影响子集的复跑结果，不能与下方 147 项相加当作独立测试总数。

## 自动化测试与桌面验证

相关测试包括原生 roster/board 解析、工具参数映射、一次性协调策略、会话恢复和
压缩后的策略刷新、任务完成判定、重新派工、角色排除、去重、图布局、回放、搜索、
中英文布局、侧栏入口、工蜂会话跳转及既有工蜂输入框回归。

参考界面与核心优化后的最终定向集合为 **147 项通过，2 项按配置跳过**，包含实际 GIF
保存并解码多帧、增量索引与元数据刷新、继承用量过滤、父级与上下文来源分离的回归。
跳过项为默认关闭的真实模型调用和可选截图用例；原生模型调用已通过显式 opt-in
独立运行。没有运行仓库全量测试。

合成性能基准：10000 条留言、32 个工蜂、200 个回放位置。旧全量扫描为 3549.625 ms，
索引构建 176.968 ms、回放 211.015 ms（合计 387.983 ms，约 9.1 倍改善）。两者任务
统计均为 6400、连线统计均为 177412。经过 JSON roundtrip 后追加 10 条留言只处理
10 条新增记录，耗时 6.586 ms。此为本机测试结果，不是任何设备的性能保证。

构建与截图环境：Windows 11、Flutter 3.47.5、Dart 3.13.4、Visual Studio C++
Build Tools。`bao_iroh` 使用固定 Rust 1.97.1 在短临时目录中真实编译成功，再经
项目原有 prebuilt hook 复用 DLL；没有使用 stub。依赖锁文件保持主线版本。

桌面截图由 [swarm_smoke.dart](../tool/swarm_smoke.dart) 启动完整 `BaoCodeApp`，
通过指针事件打开蜂群、切换四个标签页、拖宽侧栏、切换关系图和播放历史。程序把
Flutter 错误与断言写入 `result.json`，出现渲染错误会失败。

截图中的会话、任务和用量是明确标注的演示数据，不是上述付费模型验证的截图。
面板图从同一张真实桌面应用帧按可见边界裁出，完整应用截图一并保留。最终桌面运行
生成 **34 张截图、19 项交互检查全部通过、0 个渲染错误**；GIF 实测为 720×236、
12 帧、6 秒。

| 页面 | 已保存的样例 |
| --- | --- |
| 概览 | [深色](antigravity-swarm/screenshots/zh-dark-01-overview-pane.png) · [浅色](antigravity-swarm/screenshots/zh-light-01-overview-pane.png) |
| 讨论板 | [Markdown、频道、发送者与引用](antigravity-swarm/screenshots/zh-dark-02-board-pane.png) |
| 成员 | [当前与已退出成员](antigravity-swarm/screenshots/zh-dark-03-members-pane.png) |
| 蜂巢图 | [深色](antigravity-swarm/screenshots/zh-dark-04-graph-plan-pane.png) · [浅色](antigravity-swarm/screenshots/zh-light-04-graph-plan-pane.png) |
| 工蜂详情 | [选中工蜂与会话入口](antigravity-swarm/screenshots/zh-dark-selected-member.png) |
| 提及图 | [方向、次数与筛选](antigravity-swarm/screenshots/zh-dark-05-graph-mentions-pane.png) |
| 动画 | [实际导出的 GIF](antigravity-swarm/screenshots/zh-dark-replay.gif) |
| 完整窗口 | [实际 BaoCodeApp 集成](antigravity-swarm/screenshots/zh-dark-full-app.png) |

原始证据：[相关测试日志](antigravity-swarm/evidence/related-tests.txt)、
[原生验证摘要](antigravity-swarm/evidence/native-smoke.json)、
[性能测量](antigravity-swarm/evidence/timeline-benchmark.json)、
[桌面交互结果](antigravity-swarm/evidence/windows-smoke.json)。

## 复现

参见 [功能与复现说明](antigravity-swarm.md)。原生验证的命令如下；指定当前安装路径
及账号可用模型即可，不需要复制用户历史对话或输出凭据：

```sh
REAL_AGY_SWARM_TEST=1 \
AGY_EXECUTABLE=/path/to/agy \
AGY_SWARM_MODEL=gemini-4-neon-low \
AGY_SWARM_REPORT=build/artifacts/antigravity-swarm/fork-report.json \
flutter test --no-pub --concurrency=1 test/swarm/swarm_model_test.dart \
  --plain-name 'Real agy acp'
```

原生 fork 的证据来自执行该调用的工蜂自身 transcript。只采集协调者 ACP 工具输出
会漏掉嵌套调用；测试同时检查这两处，且要求辅助工蜂真实存在并完成任务。

## 当前边界

- 自动模型选择由原生协调者按指令执行，并由原生 status/roster 确认。BaoCode 不在
  已执行完的通知上伪造设置成功。
- 每个原生会话只追加一次协调策略，普通多轮消息不重复；显式 `/swarm`、恢复或
  压缩后重新提供。
- 回放使用当时可见的留言板证据，当前任务分组不是完整历史计划快照。
- 关系图提供蜂巢与提及图、工蜂头像与协作连线、匀速/时间间隔回放、倍速、筛选及
  GIF 导出。导出限制帧数与尺寸，压缩在后台 isolate 进行。
- 上游贡献文档写明不再接受公开代码贡献。本次按需求准备完整中文 PR 材料；实际
  是否能够创建、是否被接收，以 GitHub 状态和维护者决定为准。
