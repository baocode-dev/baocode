# 双模式 Agent 示例插件

一个插件包同时提供「CTF 助手」和「逆向分析」。它只有清单、本地化文案和提示词，
没有 `main`、JavaScript、MCP 服务或额外进程，不修改工具审批设置。

**需要包含本 PR 的 BaoCode 构建**。未合入该接口的官方版本不会识别这些模式；
这也不是可在其他编辑器中执行的通用扩展。

## 打包与安装

在仓库根目录执行（Python 3，仅标准库，无需 pip）：

```powershell
python -X utf8 examples/extensions/ctf-agent/pack.py
```

输出为 `.tmp/ctf-agent/baocode-examples.ctf-agent-1.0.0.vsix`。
把它拖入 BaoCode，通过现有 VSIX 安装确认框安装即可。不需要修改
`extensions.json`，也不要仅把源文件夹放进扩展目录：宿主从安装清单读取插件。

首次验证使用两个新会话：一个选「CTF 助手」，另一个保留「Agent」。
前者应使用 CTF 提示词，后者不带插件提示词；「逆向分析」演示独立系统提示词。
从原有扩展管理界面禁用或卸载插件后，两项贡献应从可选列表移除。

## 两个模式

| 模式 | `promptMode` | 用途 |
| --- | --- | --- |
| CTF 助手 | `append` | 在宿主与工作区提示词后追加分析、实验和复现流程 |
| 逆向分析 | `replace` | 为所选会话提供独立的系统提示词 |

选择器 ID 为 `plugin:baocode-examples.ctf-agent/ctf` 和
`plugin:baocode-examples.ctf-agent/reverse`。界面文案通过
`package.nls.json` / `package.nls.zh-cn.json` 提供。

修改 `prompts/*.md` 后重新打包并安装，宿主读取更新后的提示词。
插件不执行打包脚本；`pack.py` 只在开发者手动调用时运行，不进入 VSIX。

## 使用边界

- 模式配置作用于选中它的会话，不改全局 CLI 配置，不修改其他会话。
- 用户的权限选择仍有效，提示词不授予额外工具权限。
- `replace` 只替换宿主提交的系统提示词；不承诺清除历史消息、项目指令、
  记忆、技能或 MCP 服务提供的内容。需要干净历史时使用新会话。
- 当前接入 `ClaudeCodeKernel` 的内置核心与 CLI 启动配置；没有为其他内核
  提供通用兼容承诺，也没有实现完整的上下文来源隔离。
- 运行中切换、更新或移除模式应在下一轮使用新启动配置；不把已经发出的
  请求和历史内容追溯改写为另一模式。

## 开发验证

```powershell
flutter test --no-pub test/extensions/agent_mode_example_test.dart test/extensions/agent_mode_extensions_test.dart test/extensions/capabilities/capability_analysis_test.dart test/kernel/agent_mode_kernel_test.dart
```

示例集成测试读取本目录的真实文件，打包、安装并检查两个模式的标签、提示词、
禁用、启用和卸载；它不调用外部模型。测试仍需要本项目通常使用的 Flutter
与原生依赖构建环境。
