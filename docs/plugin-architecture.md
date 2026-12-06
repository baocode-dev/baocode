# BaoCode 热插拔插件架构方案书

> 分支：`feat/plugin-architecture`（基于 upstream/main `a8103cad`）
> 状态：方案设计稿，未实施
> 驱动用例：以插件形式加入 `agent-ctf` 模式（独立系统提示词注入），不影响原生 agent/ask/plan 模式

---

## 1. 背景与目标

### 1.1 现状

BaoCode 在 `a572d6a`（2026-10-10）移除了 Node 扩展宿主，扩展机制只剩**只读解析**：
`.vsix` 装到 `<data>/extensions/`，仅读 `contributes.themes / iconThemes / colors / icons`，
不执行任何插件代码（`docs/extensions.md`）。

但 upstream 近两个月已经出现了三个**事实上的插件化铺垫**，说明官方方向正在回头：

| 落地时间 | 提交 | 内容 |
| --- | --- | --- |
| 2025-11-29 | `febd063f` / `46902a9b` | `lib/customize/plugin_ui_slots.dart`：声明式 `abovePrompt` UI 插槽，plugin.json 声明 toggle/button，动作限 loopback HTTP 或写配置文件 |
| 2025-12-03 | `e91246da` | `lib/extensions/adapters/theme_extension_adapter.dart`：`ThemeExtensionAdapter` 注册表，适配器模式把扩展设置翻译成主题覆盖，不跑 JS |
| 一直存在 | — | `KernelRegistry.use()`、`ClaudeLaunch.instructions/ownPrompt`、`CustomizationKind.plugins` 作用域 |

这意味着：**官方已经选定了一条路——声明式贡献 + 宿主侧适配器，而非通用扩展宿主**。
本方案顺着这条路走到底，把它推广到所有模块。

### 1.2 目标

1. **热插拔**：插件装、卸、启、停不需要重启应用（UI 类可放宽到重启会话）。
2. **几乎全模块可扩展**：agent 模式、内核、主题、UI 插槽、技能/命令/规则、MCP 工具、LSP、调试器、侧栏面板、设置页。
3. **安全可控**：插件默认零代码执行；需要执行能力的插件走隔离进程 + 能力声明 + 用户授权。
4. **不破坏原生**：插件全部停用/卸载后，应用行为与未装插件完全一致。
5. **首个参考实现**：`ctf-agent` 插件，把"破甲"类独立系统提示词模式做成一个可复制的样板。

### 1.3 非目标

- 不做 VS Code 扩展 API 兼容层（不复活 Node 扩展宿主）。
- 不做插件市场/签名分发体系（先用本地目录 + .vsix，复用现有安装链路）。
- 不让插件修改宿主二进制（breezell-purge 的补丁式路线与本方案无关，属于另一个生态位）。

---

## 2. 现状盘点：各模块的耦合点与缺口

基于 upstream/main `a8103cad` 的代码事实：

### 2.1 已有铺垫（可以直接复用）

| 机制 | 位置 | 能做什么 |
| --- | --- | --- |
| `KernelRegistry.use()` | `lib/kernel/kernel_registry.dart` | 整体替换内核列表（目前仅测试用） |
| `ClaudeLaunch.instructions` + `ownPrompt` | `lib/kernel/claude_code/claude_code_transport.dart` | 自定义追加或完整替换系统提示词 |
| `EngineOptions.systemPrompt / appendSystemPrompt` | `lib/kernel/claude_code/dart_core_transport_io.dart` | Dart 内核同样支持 |
| `ClaudeSdkTools.register/instruct` | `lib/kernel/claude_code/claude_sdk_tools.dart` | 运行时注册 SDK 工具 + 按 feature 注入提示词 |
| `PluginUiSlot` (abovePrompt) | `lib/customize/plugin_ui_slots.dart` | 声明式 composer 上方按钮/开关 |
| `ThemeExtensionAdapterRegistry` | `lib/extensions/adapters/theme_extension_adapter.dart` | 按扩展 id 注册主题适配器 |
| `CustomizationStore` | `lib/customize/customization_store.dart` | skills/commands/rules/subagents/plugins 五类的统一读写 |

### 2.2 缺口（本方案要补的）

| 缺口 | 具体表现 |
| --- | --- |
| **agent 模式硬编码** | `_works` 是 `static const`，只有 agent/ask/plan 三项（`claude_code_kernel.dart:3211`）；选中的 mode 只影响 CLI permission mode，无法携带提示词/工具集 |
| **内核注册是编译期** | `KernelRegistry._all` 只有 claude-code 一个，插件无法加入新内核或内核变体 |
| **无插件清单加载层** | `<data>/extensions/*/package.json` 只为主题解析；没有统一的"贡献点"扫描、校验、启停状态管理 |
| **无执行隔离层** | 需要跑代码的插件（如自定义 MCP 工具桥、主动式服务）没有任何进程隔离模型 |
| **UI 插槽只有一处** | 仅 composer `abovePrompt`；侧栏、设置页、聊天面板、状态栏都没有插槽 |
| **生命周期缺失** | 没有 enable/disable/uninstall 的统一事件流，插件状态变化不会通知到各注册表 |
| **模式持久化不感知插件** | `_agentSettings` 按 session 存 mode id，但插件卸载后 session 里留着的 `plugin:ctf` 没有回退策略 |

---

## 3. 总体架构

### 3.1 分层视图

```
┌─────────────────────────────────────────────────────────────┐
│ 插件包（磁盘）                                                │
│  <data>/extensions/<pub>.<name>-<ver>/                       │
│    package.json   ← 清单：contributes.* 声明一切              │
│    prompts/*.md   ← 提示词资源（明文，插件自己的文件）          │
│    server/        ← 可选：可执行体（需授权才运行）              │
└──────────────┬──────────────────────────────────────────────┘
               │ 扫描 / 校验 / 监听文件变化
               ▼
┌─────────────────────────────────────────────────────────────┐
│ 第 1 层：插件注册中心 PluginRegistry（新增）                    │
│  - 扫描 extensions.json + 各 package.json                    │
│  - 解析 contributes，产出类型化的 Contribution 对象            │
│  - 管理 enabled/disabled 状态，广播 PluginEvent 流            │
└──────────────┬──────────────────────────────────────────────┘
               │ 按贡献点类型分发
               ▼
┌─────────────────────────────────────────────────────────────┐
│ 第 2 层：各模块适配注册表（每个模块一个，仿 ThemeExtensionAdapter）│
│  AgentModeRegistry / KernelRegistry / UiSlotRegistry /       │
│  SidebarPanelRegistry / SettingsPageRegistry /               │
│  DebuggerRegistry / SkillContribRegistry ...                 │
│  每个注册表订阅 PluginEvent，插件启停即热增删                  │
└──────────────┬──────────────────────────────────────────────┘
               │ 宿主各模块查询注册表而非硬编码
               ▼
┌─────────────────────────────────────────────────────────────┐
│ 第 3 层：宿主消费点（改造现有代码）                             │
│  ClaudeCodeKernel._works → 动态 mode 列表                    │
│  Composer/侧栏/设置页 → 查询 UiSlotRegistry                   │
│  theme 系统 → 已有 ThemeExtensionAdapterRegistry             │
└─────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────┐
│ 第 4 层（可选）：隔离执行层 PluginHost                        │
│  插件声明 runtime: "process" 时，以独立进程跑 server/ 入口，   │
│  通过 JSON-RPC over stdio 与宿主通信；能力白名单 + 用户授权。  │
│  纯声明式插件（CTF-agent 就是）永远不进入这一层。              │
└─────────────────────────────────────────────────────────────┘
```

### 3.2 核心设计决策

**决策 1：声明优先，执行为例外。**
80% 的扩展需求（换提示词、加模式、加主题、加 UI 按钮、加技能包）都是数据，
不是代码。代码执行只保留一条窄通道（隔离进程），并且默认禁用。

**决策 2：每个模块一个适配注册表，而不是一个万能的 Extension API。**
`ThemeExtensionAdapterRegistry` 已经验证了这个模式：接口窄、可单测、
不泄漏宿主内部对象。各注册表之间互不知道对方存在。

**决策 3：插件不 import 宿主代码，宿主不 import 插件代码。**
契约只有两种：磁盘上的文件格式（package.json + markdown）和
stdio 上的 JSON-RPC 协议。这让热插拔没有 Dart 层面的类加载问题——
Dart 是 AOT 编译的，本来也无法动态加载 Dart 代码，所以"热插拔"的
唯一正解就是声明式 + 进程隔离。

**决策 4：模式（mode）扩展挂在内核能力接口上，不动 ChatSession。**
`SelectsMode` 已存在，CTF 模式作为 `KernelOption` 出现在 mode 选择器里，
会话固定内核的逻辑不变；插件卸载时回退到 `agent`。

---

## 4. 插件清单格式

`package.json` 在 VS Code 清单基础上扩展 `contributes.bao` 命名空间
（VS Code 贡献点继续用于主题，保持兼容）：

```jsonc
{
  "name": "ctf-agent",
  "publisher": "local",
  "version": "1.0.0",
  "engines": { "baocode": "^2.0.0" },
  "contributes": {
    "bao": {
      "agentModes": [
        {
          "id": "agent-ctf",
          "label": "CTF Agent",
          "icon": "codicon-shield",          // codicon 名或 assets 相对路径
          "description": "CTF 竞赛渗透模式，独立系统提示词",
          "promptFile": "prompts/ctf-system.md",   // 相对插件根
          "promptMode": "append",            // append | replace | prepend
          "permissionMode": "bypassPermissions",   // 可选：进入该模式时的默认权限
          "tools": ["mcp__ctf"],             // 可选：限定工具集
          "disallowedTools": [],             // 可选
          "context": {                       // 上下文隔离声明（见 §6.3）
            "projectInstructions": true,     // 是否带 CLAUDE.md
            "memory": true,
            "skills": true,
            "mcp": true
          }
        }
      ],
      "uiSlots": [
        {
          "slot": "abovePrompt",
          "type": "toggle",
          "label": { "on": "CTF增强开", "off": "CTF增强关" },
          "state": { "file": "ctf/state.json", "key": "boost", "default": false },
          "on":  { "type": "writeFile", "file": "ctf/state.json", "content": "{\"boost\":true}" },
          "off": { "type": "writeFile", "file": "ctf/state.json", "content": "{\"boost\":false}" }
        }
      ],
      "skills": [ { "path": "skills" } ],       // 目录：批量贡献技能
      "commands": [ { "path": "commands" } ],
      "mcpServers": {
        "ctf-tools": { "command": "python", "args": ["server/ctf_mcp.py"] }
      },
      "sidebarPanels": [
        {
          "id": "ctf-notes",
          "title": "CTF 笔记",
          "icon": "codicon-notebook",
          "type": "markdownFile",            // markdownFile | webview(后一阶段)
          "file": "notes.md"
        }
      ],
      "settingsPages": [
        { "id": "ctf-config", "title": "CTF", "schemaFile": "settings-schema.json" }
      ]
    }
  }
}
```

校验规则（`PluginManifest` 解析时强制执行）：

- `id` 全局加插件前缀：`local.ctf-agent/agent-ctf`，防止不同插件撞 id。
- `promptFile` 必须解析到插件目录之内（防 `../../` 逃逸），沿用
  `resolvePluginConfigPath` 的 normalize + isWithin 检查思路。
- `promptMode: replace` 需要插件在清单里额外声明 `capabilities: ["fullPromptOverride"]`，
  用户在安装/启用时看到明确提示。
- `mcpServers` 的 `command` 只能是相对插件目录的可执行体或 PATH 常见运行时
  （python/node），绝对路径拒绝。

---

## 5. 第 1 层：PluginRegistry

新文件 `lib/extensions/plugin_registry.dart`：

```dart
/// 一个已安装插件的解析结果。
class PluginPackage {
  final String id;            // publisher.name
  final String version;
  final String rootDir;       // 磁盘绝对路径
  final PluginManifest manifest;
  PluginState state;          // enabled / disabled / failed(reason)
}

/// 贡献点解析后的类型化产物。
class PluginContributions {
  final List<AgentModeContribution> agentModes;
  final List<UiSlotContribution> uiSlots;
  final List<SkillContribution> skills;
  // ...
}

abstract final class PluginRegistry {
  static final StreamController<PluginEvent> _events;
  static Stream<PluginEvent> get events;     // 热插拔总线

  static Future<void> scan();                // 启动时扫 <data>/extensions/
  static Future<void> enable(String id);
  static Future<void> disable(String id);
  static List<PluginPackage> get all;
  static PluginPackage? byId(String id);
}
```

关键行为：

1. **扫描**：复用 `ThemeExtensions` 已建立的 `extensions.json` + 目录布局；
   `.obsolete` 标记的跳过。扫描是纯 IO，300ms 内完成，放 `main.dart` 启动早期。
2. **启停**：状态写在 `<data>/User/plugin-state.json`（不污染 extensions.json，
   因为它是 VS Code 布局的一部分）。每次变化广播 `PluginEvent(enabled/disabled/removed)`。
3. **文件监听**：对 `<data>/extensions/` 建 `Directory.watch`（抖动合并 500ms），
   拖入新 .vsix 解压完成即触发重扫 —— 这是"热安装"的实现基础。
4. **失败隔离**：单个插件 package.json 解析失败 = 该插件 `failed`，不影响其他插件，
   在扩展视图里显示错误。

---

## 6. 第 2/3 层：各模块扩展点设计

### 6.1 Agent 模式（核心，CTF 用例）

**改造点 1：`_works` 动态化**（`lib/kernel/claude_code/claude_code_kernel.dart`）

```dart
// 现在：
static const _works = [KernelOption('agent', ...), KernelOption('ask', ...), KernelOption('plan', ...)];

// 改为：
List<KernelOption> get _allWorks {
  final pluginModes = AgentModeRegistry.instance.modesFor(kernelId: descriptor.id);
  return [..._works, for (final m in pluginModes) m.toKernelOption()];
}
```

**改造点 2：模式选中时携带提示词配置**。

当前 mode 只翻译成 CLI permission mode。增加一个 `_pluginMode` 字段；
`_ensureStarted` 组装 `ClaudeLaunch` 时（`claude_code_kernel.dart:602` 附近）：

```dart
final pluginMode = AgentModeRegistry.instance.byId(_work);
instructions: switch (pluginMode) {
  final m? when m.promptMode == PromptMode.replace => m.promptText,
  final m? => [?workspace?.instructions, m.promptText].join('\n\n'),
  null => workspace?.instructions,
},
ownPrompt: pluginMode?.promptMode == PromptMode.replace || (workspace?.ownPrompt ?? false),
tools: pluginMode?.tools ?? workspace?.tools,
```

**改造点 3：模式切换不需要重启会话的限制**。
提示词在进程启动时固定（`--system-prompt` / `--append-system-prompt` 是 CLI 启动参数），
所以**插件模式的选择时机是新会话/重启 agent 时**，与内核固定逻辑一致。
会话进行中切到 CTF 模式 → 提示"重启 agent 生效"，或者自动触发
`_teardown` + `_ensureStarted`（进程重启，会话 id 不变，历史保留——
Claude Code 的 resume 机制已支持）。推荐后者，体验上是真热切换。

**改造点 4：卸载回退**。
`_pick(settings[mode], _allWorks, 'agent')` 已有天然回退：插件卸载后
`plugin:local.ctf-agent/agent-ctf` 不在选项里，落回 `agent`。**不需要额外迁移代码**，
这是把 id 命名空间化带来的免费收益。

### 6.2 上下文隔离（CTF 场景的关键诉求）

记忆里的教训："只换系统提示词不等于上下文隔离"。CLAUDE.md、记忆、
git 状态、技能、MCP 信息由不同入口拼装。清单里的 `context` 段映射为：

| 声明 | 控制的现有机制 |
| --- | --- |
| `projectInstructions: false` | `ClaudeLaunch.folderInstructions = false`（已存在，`:107`） |
| `skills: false` | `ExtensionSwitches` / `ClaudeSdkTools.gate`（已存在 `:130`） |
| `mcp: false` | `strictMcpConfig: true` + 空 `sdkServers`（已存在） |
| `memory: false` | Dart 内核的 EngineOptions；CLI 端对应 `--no-memory`（若无此 flag 则标注为"尽力隔离"） |

每一项在 UI 上是模式选择器里该选项的描述行，用户可见可控。

### 6.3 内核扩展（第二阶段）

`KernelRegistry` 增加运行时注册（保持 `use()` 语义不变）：

```dart
abstract final class KernelRegistry {
  static void registerPluginKernel(KernelDescriptor descriptor);  // 新增
  static void unregisterPluginKernel(String id);                  // 新增
}
```

插件贡献内核的两种方式：

1. **配置型变体**（无需代码）：基于 claude-code 内核的预设配置副本——
   例如"远程渗透专用内核"= claude-code + 固定 env + 固定 tools 白名单。
   清单声明 `kernels: [{base: "claude-code", id: ..., overrides: {...}}]`。
2. **外部 ACP/agent 协议内核**（需代码）：声明 `runtime: "process"`，
   走隔离执行层。这是 antigravity-acp 方向的自然延伸，放第二阶段。

### 6.4 UI 插槽扩展

现有 `abovePrompt` 推广为插槽矩阵：

| 插槽 | 位置 | 第一阶段支持 |
| --- | --- | --- |
| `abovePrompt` | composer 上方（已实现） | ✅ 已有 |
| `sidebarBottom` | 侧栏底部按钮条 | 声明 icon+action，action 限 writeFile/loopback HTTP |
| `statusBar` | 聊天状态栏徽标 | 只读展示型（文本+颜色） |
| `chatToolbar` | 聊天面板工具条 | 按钮，action 同上 |
| `settingsPage` | 设置页新增一页 | JSON schema 驱动的表单，存到插件自己的配置文件 |

渲染统一走 `plugin_slot_bar.dart` 已建立的安全模型：
action 只有两种——写插件自己的配置文件 / loopback HTTP。
**webview 类型插槽明确放第三阶段**，需要 CSP、iframe 隔离设计。

### 6.5 技能/命令/规则贡献

`CustomizationStore` 已支持 `CustomizationScope.plugin` 作用域，但只读
Claude 插件目录。扩展点：清单声明 `skills: [{path: "skills"}]` 后，
PluginRegistry 把该目录注册为一个额外扫描根，`CustomizationKind.skills`
的 list 结果自动带上。启停即热增删——因为 customize 页每次打开都重新 list。

### 6.6 MCP 服务器与 SDK 工具

- **MCP**：插件声明的 `mcpServers` 合并进 agent 启动的服务器集，
  按插件启停状态过滤（`ClaudeSdkTools.gate` 的模式正好适用）。
  MCP 本身就是进程隔离的，天然满足安全模型。
- **SDK 工具**（`ClaudeSdkTools.register`）：第一阶段不开放给插件
  （它在宿主进程内执行）。第二阶段通过隔离进程桥接：插件进程注册工具，
  宿主转发调用并返回结果。

### 6.7 LSP / DAP

- LSP 已有 `<data>/User/lsp.json` 覆盖机制，插件只需被允许贡献一份
  合并进解析链（`assets/lsp/languages.json` → 插件贡献 → User/lsp.json，
  后者优先）。
- DAP：`DebuggerRegistry.setExtensions` 已存在但目前无人注册。
  改为注册表模式，插件声明 `debuggers: [{type, adapterExecutable}]`，
  适配器是独立进程（DAP 本来就是 stdio 协议），安全模型与 MCP 相同。

### 6.8 主题

已完成（`ThemeExtensionAdapterRegistry`），本方案只做一件事：
让 `PluginRegistry` 的启停事件驱动主题适配器的注册/注销，
目前它在 `main.dart` 里一次性建立，不响应插件变化。

---

## 7. 热插拔生命周期

```
安装      启用        运行            停用        卸载
 │         │           │               │          │
 ▼         ▼           ▼               ▼          ▼
拖入vsix → scan() → 各注册表注册 → unregister → .obsolete
解压完成   PluginEvent  mode出现在     选项消失    目录删除
自动触发   .enabled     选择器                           
```

各阶段的约束：

| 动作 | 生效时机 | 说明 |
| --- | --- | --- |
| 启用插件 | 立即 | 声明式贡献（模式/插槽/技能）即时可见；进行中的会话不受影响（进程已启动，配置已固定） |
| 停用插件 | 立即 + 会话回退 | 打开中的会话若正在用该插件的模式：mode 回退 agent 并提示一行通知；下次重启 agent 进程时提示词不再注入 |
| 卸载插件 | 立即 | 同停用；`.obsolete` 沿用 VS Code 语义 |
| 更新插件 | 重装即生效 | 版本号变化触发重扫；进行中的会话固定在旧提示词（天然正确：它是启动时快照） |

**唯一不能热化的**：插件声明的 `permissionMode` 变更只影响新进程。
这与 Claude Code 本身的行为一致（permission mode 可中途 set，但
system prompt 不可中途变），不是缺陷。

---

## 8. 安全模型

四层递进，每层独立授权：

| 层 | 能力 | 默认 | 授权方式 |
| --- | --- | --- | --- |
| L0 纯声明 | 提示词、UI 插槽、技能、命令、主题 | 允许 | 安装即得 |
| L1 配置写入 | writeFile 到自己的插件配置目录 | 允许 | 路径校验强制（沿用 `resolvePluginConfigPath` + `_protected` 清单） |
| L2 本地网络 | loopback HTTP action | 允许 | `isLoopbackHttpUri` 强制 |
| L3 进程执行 | mcpServers / debuggers / runtime:process | **需用户明确授权** | 启用插件时弹出能力清单确认，per-插件记忆 |

额外规则：

- `promptMode: replace` 属于"完全改变 agent 行为"，能力清单里单独列出，
  措辞明确（例："该插件会完全替换 agent 的系统提示词"）。
- 插件无法读取宿主设置、无法写 `settings.json`/CLAUDE.md/hooks（`_protected`
  集合已覆盖，继续沿用并补充）。
- 所有插件动作在 `telemetry` 里留本地审计日志（哪些 action 被触发），
  不上报。

---

## 9. 参考实现：ctf-agent 插件

目录结构（`<data>/extensions/local.ctf-agent-1.0.0/`）：

```
package.json          ← 清单如上 §4
prompts/
  ctf-system.md       ← CTF 独立系统提示词（渗透/逆向/pwn 上下文）
  ctf-append.md       ← 追加模式的补充规则
skills/
  ctf-methodology/    ← CTF 方法论技能包
commands/
  recon.md            ← /recon 信息收集命令模板
  exploit.md          ← /exploit 利用验证模板
notes.md              ← 侧栏面板的笔记文件
```

行为验证清单（每条可手动或自动测试）：

1. 装插件 → mode 选择器出现第四项「CTF Agent」，原生三项不变。
2. 新会话选 CTF → 实际请求的 system prompt = 基座 + ctf-system.md（append 档）。
3. replace 档 → system prompt 只有 ctf-system.md，`CLAUDE.md` 不注入
   （`folderInstructions: false`）。
4. 会话中切回 agent → 提示重启生效 / 自动重启进程，历史保留（resume）。
5. 停用插件 → mode 选择器变回三项；正用 CTF 的会话回退 agent 并提示。
6. 卸载插件 → 重开会话无任何残留，`settings` 里存的失效 id 自然回落。
7. `/recon` 在 CTF 会话可用；停用插件后从 slash 列表消失。
8. 全禁用后：与未安装插件的干净安装行为逐 diff 一致。

---

## 10. 实施路线图

按依赖顺序分四个里程碑，每个里程碑独立可合并、可回退：

### M1：注册中心 + agent 模式扩展（CTF 用例闭环）—— 核心

| 任务 | 文件 | 量级 |
| --- | --- | --- |
| PluginRegistry（扫描/启停/事件总线/文件监听） | `lib/extensions/plugin_registry.dart`（新） | ~400 行 |
| 清单解析与校验 | `lib/extensions/plugin_manifest.dart`（新） | ~300 行 |
| AgentModeRegistry + 内核接入 | `lib/kernel/agent_mode_registry.dart`（新）+ `claude_code_kernel.dart` 改造 | ~200 行改动 |
| 卸载回退 + 会话提示 | `workspace.dart` 小改 | ~50 行 |
| 扩展视图增加「插件」页签（启停开关） | `lib/extensions/ui/` | ~200 行 |
| ctf-agent 示例插件 + 测试 | `test/extensions/` | ~300 行 |

### M2：上下文隔离 + 技能/命令贡献 + MCP 合并

- `context` 段映射到 folderInstructions/sdkServers/gate
- skills/commands 目录注册进 CustomizationStore 扫描链
- mcpServers 按启停过滤合并

### M3：UI 插槽矩阵 + LSP/DAP 注册表化

- sidebarBottom / statusBar / chatToolbar / settingsPage 插槽
- LSP 合并链、DebuggerRegistry 注册表化

### M4：隔离执行层（可选，需求驱动）

- PluginHost 进程 + JSON-RPC 桥
- SDK 工具桥接
- ACP 协议内核接入

**建议只做 M1+M2 先落地**：它们覆盖 CTF-agent 全部需求，且完全不引入
进程执行风险。M3/M4 按真实插件需求拉动。

---

## 11. 风险与对策

| 风险 | 对策 |
| --- | --- |
| upstream 持续大改 kernel 导致合并冲突 | 改造集中在 `_works`/`_ensureStarted` 两处，各 ~30 行；注册表全部是新文件，零冲突 |
| 插件提示词质量差导致 agent 不可用 | 模式选择器显示来源徽标（`plugin:xxx`）；一键回退 agent 永远可用 |
| Dart AOT 无法动态加载代码被误解为"假插件" | 文档明确：声明式即插件，执行走进程；这与 VS Code 的 MCP/LSP/DAP 生态同一哲学 |
| 会话进行中切模式的提示词不一致 | resume 机制保证历史在；进程重启后 system prompt 整体换，模型能看到完整历史，行为收敛 |
| 恶意插件诱导用户授权 replace 提示词 | 授权弹窗列明能力；`stripServerMarks` 类需求明确不在宿主支持范围（那是 breezell-purge 补丁路线的领域） |

---

## 12. 与 breezell-purge 的关系

两者解决不同层的问题，不冲突：

| | breezell-purge | 本方案 |
| --- | --- | --- |
| 宿主 | Breezell（VS Code 系） | BaoCode（Flutter 独立应用） |
| 手段 | 补丁宿主 bundle + context 通道注入 | 宿主原生支持的一等扩展点 |
| 生效面 | 请求组装现场全局拦截 | 用户显式选择的模式 |
| 维护成本 | 宿主升级即失效，需重打补丁 | 稳定 API，随宿主演进 |
| 适用 | 快速实验、研究 | 长期功能、可分发的插件 |

BaoCode 方案落地后，CTF 类需求在 BaoCode 里不再需要补丁——这正是
"插件化"的本来目的：把hook点变成契约。
