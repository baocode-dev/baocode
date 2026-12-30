# WorkBuddy

将 **WorkBuddy 桌面端** 或腾讯官方独立 **CodeBuddy CLI** 接入 **BaoCode**，支持 **Windows、macOS、Linux** 三平台，基于原生双向 `stream-json` 协议提供实时流式对话、多账号隔离与调度、积分查询、每日自动签到以及自定义模型（BYOK）。

## 核心能力

- **三平台开箱即用**：完整适配 Windows（含 WorkBuddy 5.13+ 多版本 `versions/` 目录与注册表自动识别）、macOS 和 Linux，自动探测运行环境、自带 Node.js 与离线模型目录。
- **双运行环境**：自动优先接入已安装的 WorkBuddy 桌面端内置 CLI；未装桌面端时可切换「独立 CodeBuddy CLI」并在插件面板一键安装免 Node.js 官方原生版（支持国内 `codebuddy.cn` 与国际 `codebuddy.ai` 站点）。
- **多账号隔离与调度**：浏览器登录账号保存在插件独立私有目录中，不读取、不顶掉桌面端或终端登录；官方 API Key 存入系统钥匙串；支持「手动指定 / 顺序使用 / 轮询分配 / 剩余额度最多」4 种调度策略，并发会话互不干扰。
- **积分查询与每日自动签到**：查看剩余积分、积分包明细与模型消耗倍率；默认按北京时间每日自动签到，BaoCode 启动时自动检查当天是否漏签。
- **自定义模型（BYOK）优先**：支持在插件面板直接增删改 `models.json` 自定义模型，无需登录云端账号也能直接使用。
- **三态智能网络代理**：默认仅对 WorkBuddy 官方国内域名直连，海外 BYOK 模型与命令行工具继续跟随 BaoCode 代理。
- **完整原生协议体验**：支持流式思考与工具调用、权限审批、交互提问、消息排队与取消、思考档位切换、MCP 桥接（默认开启 `--strict-mcp-config` 屏蔽桌面端自带冗余插件 MCP）、上下文明细统计、文件/对话回退及跨插件无缝接力。

## 快速上手

1. **安装运行环境**：本机已装 WorkBuddy 桌面端时保持默认「自动（桌面端优先）」即可；未装桌面端则在设置中切到「仅独立 CodeBuddy CLI」并点击面板里的 **安装 CodeBuddy CLI**。
2. **登录或配置模型**：在插件详情页点击 **浏览器登录**、**添加 API Key**，或在「自定义模型」卡片点击 **添加模型**。
3. **切换使用**：在对话底部模型选择器左侧选择 **WorkBuddy** 即可开始对话，支持在同一会话内与其他 Agent 无缝切换。

## 注意事项

- 插件与桌面端登录态严格隔离，首次使用云端模型需在插件面板完成一次浏览器登录（纯用自定义模型无需登录）。
- 默认开启 **仅暴露 BaoCode 的 MCP 服务**（`strictMcpConfig: true`），如需使用 WorkBuddy 桌面端自带的插件 MCP 可在设置中关闭。

## 仓库与致谢

- 源码仓库：[yangshuai-lxx/baocode-plugin-workbuddy](https://github.com/yangshuai-lxx/baocode-plugin-workbuddy)（MIT 许可证）
- `icon.svg` 源自 WorkBuddy 官方标识，仅用于插件识别，版权与商标归原权利方所有。
