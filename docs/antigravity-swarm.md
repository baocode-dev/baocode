# Antigravity 原生蜂群模式

在 Antigravity 会话中输入 `/swarm` 后，BaoCode 可以打开原生蜂群面板，查看概览、
讨论板、成员和关系图。协调者及工蜂仍由 Antigravity 运行；BaoCode 使用原有子智能体
接入链路读取共享留言板、成员表、任务计划和工蜂会话记录。

## 使用方式

1. 选择 Antigravity 模型，发送 `/swarm` 加上具体任务。
2. 新蜂群首次出现时自动打开侧栏。输入框上方的“打开蜂群”和侧栏入口可再次打开；
   内嵌聊天使用对话框展示。
3. 概览按任务主题组织工作；讨论板和成员支持搜索、过滤与展开详情。点击成员打开
   它已经存在的会话，不额外创建工蜂或模型调用。
4. 关系图可切换蜂巢图和提及图，逐条或自动回放，调整倍速与播放间隔，展开 `@all`
   连线、隐藏不活跃成员。手动定位暂停实时跟随，“最新”恢复跟随。
5. “导出 GIF”捕获实际图形帧，支持进度与取消；结束后恢复原来的回放位置或实时状态。

面板通过 `ChatSession.swarm` 更新，不需要额外启动叙述模型或为界面另建轮询进程。
仍兼容已有叙述者数据。

## 自动选模、运行模式与上下文

BaoCode 在原生协调者的 `/swarm` 请求中追加有界的协调策略，要求先查询真实模型目录
和额度，按任务选择工蜂模型，尊重用户明确指定，并用原生状态确认结果。实际模型变更
由 `swarm add` / `swarm model` 执行，工具通知不会被改写成虚假的“设置成功”。

后续轮次优先按名称唤醒已有等待工蜂。新辅助工蜂需要已有上下文时，可以使用原生
`fork`。创建者和上下文来源分别记录：例如 `one-reader` 创建辅助工蜂，却借用
`coordinator` 的历史。成员界面只展示原生记录支持的模型、父级、上下文来源、模式
和思考强度。

如果安装的 CLI 未提供每工蜂独立的模式或思考强度参数，界面不能凭空提供这项能力。
策略保持当前权限，要求只使用原生工具公布的选项，不自动开启绕过审批或全部批准。
模型名称中的强度选项也不等于权限授权。

协调策略每个原生上下文只注入一次，普通多轮消息复用已有历史；显式 `/swarm`、重启
或压缩后重新提供。提供方是否命中缓存由实际调用记录决定。成员区的缓存数字仅统计
已加载步骤中的缓存读取，不是整个会话的账单汇总。

## 完成判定、回放索引与用量

`plan.tasks` 将工蜂名称映射到任务说明，`plan.threads[].tasks` 列出所属工蜂。
完成或停滞以该工蜂自己的 `[done]` / `[stall]` 前缀报告为证据；引用标记、辅助角色
转述、停止或终止都不会自动算作任务成功。

启动简报在开头定向提及接收者。协调者或真实父级直接重新派工后，该任务进入下一轮，
等待工蜂再次报告。其他简报正文中的顺带提及不会重置任务。每个工蜂只计一次，未分组
任务归入“其他”；没有计划时以实际工蜂表为基础。

回放索引将成员事件和有向提及按序保存，通过二分查找定位历史帧，最多缓存 24 帧。
JSON 重建的快照仍可复用前缀；追加仅处理新留言，状态或模型等元数据变化不重新解析
全部历史。回放按实际消息推进，不因序号缺口生成大量空帧。隐藏面板或启用减少动画
时停止播放。当前计划与成员表不是完整的历史生命周期日志，历史详情不会冒充当时的
实时工蜂活动。

用量归属优先使用调用自身模型，再回退到原生已应用模型。fork 复制的历史记录只有在
来源、创建时间和完整调用指纹都能确认时才排除；不能把首次观察到的整段工蜂记录
全部丢弃。指纹保存固定长度 SHA-256 摘要，避免长期保留文件内容等大段工具参数。

## 复现测试

按仓库要求只运行相关测试，不运行整个测试套件：

```sh
flutter test --no-pub --concurrency=1 \
  test/swarm_presentation_test.dart \
  test/swarm/swarm_timeline_test.dart \
  test/swarm/swarm_export_test.dart \
  test/swarm_pane_test.dart \
  test/swarm_graph_view_test.dart \
  test/chat/swarm_pane_integration_test.dart \
  test/swarm/agy_swarm_policy_test.dart \
  test/swarm/swarm_model_test.dart \
  test/kernel/agy_transport_test.dart \
  test/chat/swarm_worker_composer_test.dart
```

实际桌面验证启动完整 `BaoCodeApp`，使用隔离的临时数据目录与明确标注的演示会话，
通过指针事件切换标签、关系图和回放，输出 PNG、GIF 和交互检查结果。
**这些截图是真实应用中的演示数据，不是真实模型输出截图。**

```sh
flutter run -d windows -t tool/swarm_smoke.dart \
  --dart-define=SWARM_SHOTS_DIR=build/artifacts/antigravity-swarm/screenshots
```

默认中文、深浅两种主题。设置 `SWARM_LOCALES=zh,en` 可同时覆盖中英文。程序记录
Flutter 异常；空白截图、交互失败或渲染溢出都不会被当成通过。

真实性能测量命令：

```sh
dart run tool/swarm_benchmark.dart
```

原生模型测试默认跳过，需要显式启用且会消耗账号额度。它建立临时工作区和独立会话
记录目录，只允许协作工具与样例文件读取，检查独立工蜂、多轮复用，以及工蜂自己
创建辅助工蜂并 fork 上下文。嵌套工具调用同时从工蜂自己的结构化记录中核验，不能
只看协调者的 ACP 输出。

```sh
REAL_AGY_SWARM_TEST=1 \
AGY_EXECUTABLE=/path/to/agy \
AGY_SWARM_MODEL=<当前账号可用的原生模型> \
AGY_SWARM_REPORT=build/artifacts/antigravity-swarm/fork-report.json \
flutter test --no-pub test/swarm/swarm_model_test.dart \
  --plain-name 'Real agy acp'
```

## Windows 原生构建说明

`bao_iroh` 需要真实 Rust/MSVC 编译。过深的工作树路径可能触发 MASM A1009；缺少
Visual Studio 包含目录和库环境也可能导致编译器检测失败。可使用项目固定的 Rust
工具链在短临时目录编译未改动的原生库，并放到原有构建钩子支持的
`packages/bao_iroh/build/prebuilt/x86_64-pc-windows-msvc/`。这与 CI 使用的预编译机制
一致，没有使用空实现或跳过原生构建。二进制构建产物和本机依赖镜像变化不应提交。

## 审阅材料

- [原始需求与验收对照](antigravity-swarm/requirements.md)
- [机制、理论和外部参考](antigravity-swarm-design.md)
- [测试、性能及真实协作验证](antigravity-swarm-validation.md)
- [全部截图、动画和证据索引](antigravity-swarm/README.md)
- [完整中文 PR 说明](antigravity-swarm/PR.md)

最初实现基于主线 `4669319f`，功能分支为 `feat/antigravity-swarm`。原工作区的
未提交改动没有带入此分支。发布时与上游的兼容性及测试结果在验证记录中另行注明。
