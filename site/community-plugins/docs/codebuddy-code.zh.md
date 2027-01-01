# CodeBuddy Code

将腾讯官方 **CodeBuddy Code CLI**（`@tencent-ai/codebuddy-code`）通过原生 **ACP 协议**（`codebuddy --acp`）接入 **BaoCode**，支持 **Windows、macOS、Linux** 三平台，提供强制隔离的多账号 OAuth 会话链、托管 API Key 槽位、全局共享的自定义模型表单、只读 Credits 额度追踪、Buddy 加油站每日签到与猫猫旅行自动化。

## 核心能力

- **一键安装与更新 CLI**：插件面板内置官方最新版本检测，未安装时支持调用官方原生安装脚本一键安装，有新版本时支持一键执行 `codebuddy update` 原地升级。
- **强制隔离的多账号 OAuth**：每个浏览器登录槽位拥有独立隔离的 `HOME / USERPROFILE` 与 `refreshToken` 会话链，绝不读取或复用本机 CLI 凭证，避免与终端 `codebuddy` 或 WorkBuddy 桌面端互踢；支持国际版（Google / GitHub）、国内版（微信 / 手机号）、iOA 企业版与私有化部署。
- **API Key 槽位与负载均衡**：API Key / Auth Token 加密存于系统密钥链，支持「手动选择 / 优先消耗当前 / 轮询分配 / 剩余额度最多」4 种多账号负载策略与并发会话隔离。
- **全局共享自定义模型（原生多字段表单）**：通过 BaoCode 原生 `promptForm` 单弹窗添加或编辑 `~/.codebuddy/models.json` 中的 OpenAI 兼容模型（不写 `availableModels`，保留全部官方模型，并自动同步至所有 OAuth 槽位），支持上下文窗口多档位、最大输出 token、工具/图片/深度思考开关及 6 档推理等级（`minimal`～`max`）配置。
- **只读 Credits 额度与明细折叠**：使用当前 `accessToken` 只读查询余额与积分包（从不轮换 `refreshToken`），账号卡片默认单行显示总 Credits，可通过操作栏「展开 / 收起额度明细」即时切换积分包明细。
- **Buddy 加油站签到与猫猫旅行**：所有 OAuth 账号合并展示在紧凑卡片中，支持单账号行内签到 / 一键全部签到，以及猫猫旅行选点派出、到点自动领奖（含启动补领）和可选每日自动派出。
- **完整 ACP 能力**：支持实时模型目录、权限模式（`default / acceptEdits / plan / auto / dontAsk / bypassPermissions / fullAccess`）、推理强度、上下文窗口切换、斜杠命令与技能、图片输入、文件编辑监听、上下文用量及 MCP 转发。

## 快速上手

1. **安装 CLI**：在插件详情页顶部的 **CodeBuddy Code CLI** 卡片点击 **安装**（或手动运行官方原生安装脚本）。
2. **登录账号**：点击 **浏览器登录新账号** 或账号区 **添加账号**，选择对应版本/通道完成独立浏览器授权，或添加官方 API Key 槽位。
3. **开始对话**：在对话底部模型选择器左侧切换到 **CodeBuddy Code** 即可使用，支持在同一对话中与其他 Agent 无缝切换并保留上下文。

## 注意事项

- 浏览器 OAuth 槽位与本机终端 CLI / WorkBuddy 桌面端严格隔离，首次使用需在插件面板完成一次登录；CodeBuddy 内置终端工具看到的 `HOME` 也会指向当前槽位目录。
- 自定义模型按 CodeBuddy CLI 原生格式写入本机 `~/.codebuddy/models.json`，其中自定义模型 `apiKey` 为明文存储。
- API Key 槽位不包含用户计费令牌，不支持额度查询、每日签到与猫猫旅行。

## 仓库与致谢

- 源码仓库：[hulisang/baocode-plugin-codebuddy-code](https://github.com/hulisang/baocode-plugin-codebuddy-code)（MIT 许可证）
- `icon.svg` 与 `icon-dark.svg` 改编自 `@tencent-ai/codebuddy-code` 内置标志，仅用于插件识别，版权归原权利方所有。
