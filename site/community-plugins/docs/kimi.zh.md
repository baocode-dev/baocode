# Kimi Code CLI（BaoCode 社区插件）

通过标准 ACP（Agent Client Protocol）在 BaoCode 中接入月之暗面 **Kimi Code CLI（2.x）**，支持一键设备码登录、会员额度与加油包实时监控、API Key / 自定义网关切换，以及国内服务直连代理策略。

## 核心功能

- **原生 ACP 会话体验**：完整支持流式输出、思考档位（`effort`: Off / Low / Medium / High）、模型切换、斜杠命令、上下文与 Token 用量统计、文件修改监控（`watchEdits`）、图片输入与 MCP 工具集成。
- **权限与协作模式**：通过 Kimi CLI 原生模式控制执行策略，支持 `Default`、`Plan`、`Auto` 与 `YOLO`（自动放行，带谨慎提示）。
- **一键登录 Kimi**：在状态面板点击 **「一键登录 Kimi」** 即可自动拉起 `kimi login`，实时提取设备验证码并打开浏览器完成授权；支持随时取消并自动清理进程树，登录成功后立即刷新账号、额度与模型列表。
- **双认证模式**：
  - **CLI 终端模式（默认）**：自动复用 `~/.kimi-code` 本地 OAuth 凭据，支持中国大陆（`mainland-cn`）与国际区（`global`），自动脱敏展示邮箱与手机号。
  - **API Key 模式**：支持将 API Key 安全存储在系统钥匙串（`secret: true`），并可配置自定义 `API Base URL` 与模型 ID。
- **会员额度与加油包追踪**：实时查询 Kimi 会员多周期配额（5 小时 / 7 天 / 月度总配额 / 编程月度配额）与加油包余额（支持人民币 `¥` / 美元 `$` 展示）；当凭据过期或返回 401/403 时提供清晰中英文引导。
- **三态代理策略**：默认采用 **Kimi 直连**（仅对 `kimi.com`、`kimi.ai`、`moonshot.cn`、`moonshot.ai` 及本地回环写入 `NO_PROXY`，其余流量仍遵循 BaoCode 代理），也可切换为 **跟随代理** 或 **系统直连**。

## 前置准备：安装 Kimi Code CLI 2.x

本插件依赖 **Kimi Code CLI 2.x**（不支持旧版 Python `kimi-cli 1.x`；若检测到 1.x，状态面板会提示升级）。

### 通过 npm 安装（推荐，跨平台）

```bash
npm install -g @moonshot-ai/kimi-code
```

### 通过官方安装脚本安装

- **macOS / Linux**：参考 [Kimi Code 官方文档](https://moonshotai.github.io/kimi-code/)
- **Windows**：安装完成后执行 `kimi --version` 确认版本号为 `2.x`。

## 登录与开始使用

### 方式一：一键登录 Kimi（推荐）

1. 在 BaoCode 插件面板中打开 **Kimi Code** 状态卡片。
2. 点击 **「一键登录 Kimi」**，插件会自动获取设备授权码并打开浏览器授权页。
3. 在浏览器中核对验证码并确认登录，返回 BaoCode 即可看到已认证账号与会员额度。

> 若此前已在终端运行过 `kimi login`，插件会自动复用本地凭据，无需重复登录。

### 方式二：API Key / 自定义网关

1. 在插件设置中将 **认证模式（`authMode`）** 切换为 `apiKey`。
2. 填入 **API Key**（保存在系统钥匙串中，不写入明文配置）。
3. 如使用自建或兼容网关，可按需填写 **API Base URL** 与 **模型 ID**（默认 `kimi-k2.5`），随后点击 **「测试连接」** 验证。

## 配置项说明

| 配置项 | 分组 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `authMode` | 认证 | `cli` | 认证模式：`cli`（OAuth 一键登录 / 复用本地 CLI）或 `apiKey` |
| `apiKey` | 认证 | 空 | API Key（系统钥匙串加密存储，`secret: true`） |
| `apiBaseUrl` | 认证 | 空 | 自定义 API Base URL（仅 `apiKey` 模式生效，默认 `https://api.moonshot.cn/v1`） |
| `apiModel` | 认证 | `kimi-k2.5` | `apiKey` 模式下使用的默认模型 ID |
| `region` | 认证 | `auto` | 服务区域：`auto`（读取 `~/.kimi-code/region`）、`mainland-cn` 或 `global` |
| `binaryPath` | 运行时 | 空 | 自定义 `kimi` 可执行文件路径，留空时自动探测 PATH 与常见安装目录 |
| `extraArgs` | 运行时 | 空 | 启动 `kimi acp` 时附加的额外 CLI 参数 |
| `proxyMode` | 网络 | `bypass-kimi` | 代理策略：`bypass-kimi`（Kimi 官方域名直连）、`follow`（跟随代理）、`system`（直连） |

## 凭据过期处理

当本地 OAuth `access_token` 过期或接口返回 `401/403` 时，插件会优先使用本地 `refresh_token` **自动静默刷新并原子回写凭据**（避免轮换冲突），正常情况下无需手动干预。仅当 `refresh_token` 也失效或被吊销时，认证卡片与额度卡片会显示提醒：

- 点击状态面板中的 **「重新登录」** 重新授权；或
- 直接在会话中发送一条消息，让 Kimi CLI 尝试恢复后再点击 **「刷新」**。

## 版权与许可

- 插件源码：[MIT License](https://github.com/xgboo5t/baocode-plugin-kimi/blob/main/LICENSE)
- 图标资源：源自静态 SVG 矢量图标（CC0 1.0），无外部引用或脚本。
