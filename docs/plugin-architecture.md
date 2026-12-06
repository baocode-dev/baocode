# BaoCode 声明式 Agent 模式与后续插件架构

## 当前范围

本 PR 为模式插件提供安装、清单解析、注册、会话启动接入和示例，不是完整插件运行时。
它基于 `a8103cad` 的现有扩展安装机制：复用 VSIX、`extensions.json`、扩展启停、
能力判定以及 `ClaudeLaunch`，不引入 Node 扩展宿主，不执行插件代码。

后续仍以多模块可扩展为目标，但 UI 插槽、LSP/DAP、内核协议、工具进程等能力
不能因有了模式注册表就宣称已经支持。

## 数据流与职责

```text
VSIX：package.json + prompts/*.md
    ↓ 现有扩展安装/启停/卸载
ThemeExtensions + capability_analysis
    ↓ 读取已启用扩展快照
AgentModeExtensions
    ↓ 校验、读取提示词、发布并清理旧条目
AgentModeContributions
    ↓ 模式列表 + 变更事件
ClaudeCodeKernel
    ↓ 按所选模式组装该会话的启动配置
ClaudeLaunch → 内置核心 / CLI transport
```

- 清单解析不运行脚本；纯模式插件无须附带主题才可安装。
- 模式 ID 为 `plugin:<publisher>.<name>/<id>`，原生模式仍为 `agent/ask/plan`。
- 启动时先读取模式，再恢复会话，避免把尚未加载的模式误判为已卸载。
- 禁用、卸载、缺失提示词和解析失败移除加载器拥有的旧模式，不清除其他来源注册。
- 扫描按快照发布，旧的慢扫描不能覆盖新的禁用/卸载结果。
- 坏包不阻断其他包；读取失败可通过扫描错误回调记录。

## 清单契约

首选贡献点 `contributes.baoAgentModes`，同时接受 `contributes.bao.agentModes`。
可运行示例在 `examples/extensions/ctf-agent/`。

| 字段 | 含义 |
| --- | --- |
| `id`、`label`、`prompt` | 必填：包内模式名、显示名称、包内提示词相对路径 |
| `description`、`icon` | 说明与宿主支持的图标名称，未知图标使用默认值 |
| `promptMode` | `append`（默认）或 `replace`，不支持的值不加载 |
| `kernels` | 提供模式的 kernel descriptor ID；目前消费端是 `ClaudeCodeKernel` |
| `tools` | 可选工具配置，仍受宿主和用户权限约束 |
| `userServers` | 与启动配置中的用户 MCP 服务设置对应，不代表全部 MCP 隔离 |
| `folderInstructions` | 额外目录指令加载设置，不是关闭全部 CLAUDE.md 的总开关 |
| `permissionMode` | 兼容保留字段；模式选择不自动覆盖用户权限，不应用它提权 |

提示词为完整 UTF-8 文本，最大 256 KiB。超长或编码损坏的文件不加载，而不是
截断后悄悄提交给模型。拒绝绝对路径、驱动器路径、UNC、`..`、NTFS 流路径，
并检查文件的实际目标不经符号链接离开插件目录。

## 提示词和会话边界

`append` 在现有工作区指令后增加模式提示词；`replace` 使用模式提示词作为
宿主提交的完整系统提示词。两者都不修改全局 CLI 设置。

**替换系统提示词不等于上下文清空。** 会话历史、项目指令、技能、记忆和服务
说明来自其他入口；本阶段未实现逐来源完全隔离。需要干净历史时创建新会话。

运行中的请求使用启动时的配置，更新不能追溯改变已发请求。切换或撤销模式
需要考虑正在运行和启动中的会话，不能为了换提示词直接丢弃当前 turn。
工具权限始终独立于模式提示词，由用户现有设置决定。

## 示例与验证

示例包贡献两个模式：CTF 助手（追加）和逆向分析（替换）。两者不申请自动放行，
不绑定模型账号，不创建外部服务；中英文显示文案使用包的本地化目录。

```powershell
python -X utf8 examples/extensions/ctf-agent/pack.py
flutter test --no-pub test/extensions/agent_mode_example_test.dart test/extensions/agent_mode_extensions_test.dart test/extensions/capabilities/capability_analysis_test.dart test/kernel/agent_mode_kernel_test.dart
```

测试分层包括：清单、大小/路径约束、安装能力判定、真实示例打包安装与启停卸载、
内核启动参数和会话切换。测试需本项目原有原生依赖环境；测试被构建依赖阻断时，
不能用静态分析或人工阅读代替运行通过的结论。

## 后续多模块插件体系

以下是设计方向，不属于本次实现：

1. **统一能力与生命周期**：为不同贡献点提供所有权、启停、版本兼容、诊断、卸载
   回收和权限声明；在现有模块注册表之上收敛，不先造万能扩展 API。
2. **上下文与工具策略**：按会话控制项目指令、记忆、技能和 MCP 的来源，明确各
   transport 支持矩阵；不把追加目录指令开关误写成完整上下文隔离。
3. **工作台扩展点**：复用现有 `plugin_ui_slots` 和主题适配机制，逐项扩展插槽、
   命令、设置页、LSP/DAP 配置，分别定义卸载行为与输入边界。
4. **代码执行能力**：仅在有实际需求时设计外部进程协议、能力授权、资源回收和
   故障隔离，不加载任意宿主 Dart 对象，不以修改宿主产物作为插件接口。

每项独立讨论和测试，不保证任何插件永远无需适配新版本。大型后续改造按上游
`CONTRIBUTING.md` 的 accepted Issue 与分阶段 PR 要求推进。
