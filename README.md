<p align="right">
  <strong>简体中文</strong> · <a href="./README.en.md">English</a> · <a href="./llms.txt">llms.txt (For Agents)</a> · <a href="https://bigq749.github.io/#quotadock">官网展示</a>
</p>

<p align="center">
  <img src="./assets/readme/hero.png" width="100%" alt="QuotaDock：Obsidian Glass 深空微光玻璃风桌面 AI 额度浮窗，支持 Antigravity、Codex、OpenCode Go、Grok、Muse、Claude 与自定义平台。">
</p>

# QuotaDock

[![Release](https://img.shields.io/github/v/release/BigQ749/quotadock?display_name=tag&sort=semver)](https://github.com/BigQ749/quotadock/releases)
[![Build](https://img.shields.io/github/actions/workflow/status/BigQ749/quotadock/release.yml?label=Windows%20build)](https://github.com/BigQ749/quotadock/actions)
[![License](https://img.shields.io/github/license/BigQ749/quotadock)](LICENSE)
[![Windows](https://img.shields.io/badge/platform-Windows%2010%2F11-0078D4)](docs/download.md)
[![macOS](https://img.shields.io/badge/platform-macOS%2013%2B-111111)](docs/macos.md)

一个安静、可组合的 **Obsidian Glass 深空微光玻璃风** AI 额度浮窗：Windows 版把 **Antigravity**（Gemini Models + Other Models 双分组 5h/周合一）、Codex、OpenCode Go、Grok、Grok Bot、Muse、Claude 和自定义平台放在桌面边缘；macOS 版使用原生菜单栏与浮动面板。各平台可以按需单独打开，也可以拖到一起成为一个真正可整体移动的融合窗口。

QuotaDock is a local-first Obsidian Glass desktop quota dashboard and floating overlay for **Antigravity**, Codex, OpenCode Go, Grok, Grok Bot, Muse, Claude, and custom providers. It reads local quota snapshots, keeps provider cards independent or fused, displays live quota previews and local trend insights, and leaves downloads, updates, and credential handling under the user's control.

## 界面预览

### 融合浮窗 · Obsidian Glass（支持 Antigravity 双分组卡）
![QuotaDock 融合浮窗](docs/images/quotadock-floaters.png)

### 管理中心（实时余量胶囊预览）与本地趋势预算提醒
<table>
  <tr>
    <td width="52%" valign="top"><img src="docs/images/quotadock-center.png" alt="QuotaDock 管理中心" width="100%"></td>
    <td width="48%" valign="top"><img src="docs/images/quotadock-insights.png" alt="本地趋势与预算提醒" width="100%"></td>
  </tr>
</table>

## 为什么是 QuotaDock

| ✦ | 能力 | 体验 |
|---|---|---|
| ✨ | Obsidian Glass 视觉语言 | 深空纵向微渐变、顶部 1px 玻璃高光、统一品牌 Squircle 图标底座、语义呼吸状态点与圆角胶囊渐变进度条。 |
| 🧩 | 单卡片、双分组或融合窗口 | 支持 Antigravity（Gemini Models / Other Models 同卡双分组 5h + 周额度）；多卡拖近自动融合进单一宿主窗口。 |
| 📊 | 管理中心实时余量 + 本地趋势 | 不开浮窗也能在管理中心直接看到实时余量胶囊与同步健康状态点；内置纯本地趋势曲线与可选预算阈值提醒。 |
| 🫥 | 左、右、上藏边 | 自动藏边只作用于三个侧边；下边不触发藏边，露出的手柄长度固定。 |
| 🖱️ | 真实拖拽与拆分 | 融合窗口可整体拖动；把某张卡片拖出窗口，才会拆成独立浮窗。 |
| 🛡️ | 本地优先 | UI 只读本地 JSON；仓库不包含 Cookie、凭据、真实额度快照或个人路径。 |
| ⬆️ | 用户控制更新 | 启动时检查公开更新清单；标题栏的 `↑ 检查更新` 可查看当前版本并手动检查，发现新版本后直接下载、校验、替换并重启。 |

## 下载

**首选（Windows 安装器，最新稳定版 `v0.3.0`）：**

[⬇️ 下载 QuotaDock-Setup-0.3.0.exe](https://github.com/BigQ749/quotadock/releases/latest/download/QuotaDock-Setup-0.3.0.exe)

次要选项：

- 便携 / 应用内更新包：[QuotaDock-v0.3.0.zip](https://github.com/BigQ749/quotadock/releases/latest/download/QuotaDock-v0.3.0.zip)
- macOS 预览（Apple Silicon）：[QuotaDock-macOS-v0.3.0.zip](https://github.com/BigQ749/quotadock/releases/latest/download/QuotaDock-macOS-v0.3.0.zip)
- 校验：同版本 [SHA256SUMS.txt](https://github.com/BigQ749/quotadock/releases/latest) · 选择说明见 [docs/download.md](docs/download.md)

> **⚡ 一分钟速览（给开发者与 AI Agent）**
> - **适用场景**：Windows 10/11 / macOS 13+ 桌面实时监控 **Antigravity**（Gemini / Other 双分组）、**Codex**、**Grok**、**DeepSeek**、**OpenCode Go**、**Claude**、**Muse** 与自定义平台剩余额度。
> - **隐私与安全**：100% 本地优先、零遥测、无云端中转；凭据仅使用当前 Windows 用户 DPAPI 加密存放在本机 `%LOCALAPPDATA%\QuotaDock`。
> - **机器可读索引**：AI Agent 可直接读取 [`llms.txt`](llms.txt) 获取完整架构、下载链接与数据契约。

> **注意**
> - Windows **未代码签名**时，SmartScreen /「未知发布者」拦截属预期；**只有购买并配置 OV/EV 代码签名证书才能真正消除**。请核对 SHA-256 后选择「仍要运行」/「更多信息」。详见 [docs/download.md](docs/download.md)。
> - **不要**下载 Release 页的 `Source code (zip/tar.gz)` 当作安装包。
> - 隐私：无遥测、不上传额度/Cookie，见 [docs/privacy.md](docs/privacy.md)。

## 系统支持

| 设备 | 下载 | 状态 |
|---|---|---|
| Windows 10/11 x64 | `QuotaDock-Setup-0.3.0.exe` | ✅ 主要验证目标 |
| Windows 10/11 x86 | 同一安装包 | ✅ Inno Setup x86 兼容模式；Windows PowerShell 5.1+（推荐 7+） |
| Windows ARM64 | 暂无原生包 | ⚠️ 未作为发行版承诺；不要把 x64 安装包称为 ARM 原生版 |
| macOS 13+ Apple Silicon (arm64) | `QuotaDock-macOS-v0.3.0.zip` | 🧪 原生 SwiftUI 菜单栏/浮动面板预览版；读取本地 `providers.json` |
| macOS Intel (x86_64) | 暂无已验证包 | ⚠️ Intel 构建尚未完成真实 CI 构建，不把 Apple Silicon 包称为通用包 |
| Linux | 暂不提供 | 🧭 当前没有 Linux UI 宿主与发行版 |

安装器支持：选择安装目录、阅读 MIT 许可证、当前用户范围安装、不要求管理员权限、创建开始菜单/桌面快捷方式，以及可选的“登录 Windows 时自动启动”。安装不会删除 `%LOCALAPPDATA%\QuotaDock` 中的额度配置和凭据。简体中文安装界面在 Inno Setup 自带 `ChineseSimplified.isl` 时启用。

macOS ZIP 解压后将 `QuotaDock.app` 拖到“应用程序”文件夹即可。首次打开如果被 Gatekeeper 拦截，请在“系统设置 → 隐私与安全性”中确认允许打开；未签名/未公证是当前预览包的已知边界。macOS 数据契约和同步边界见 [macOS 版本说明](docs/macos.md)。

## 功能

- 在一个 Obsidian Glass 风格的管理中心中选择 **Antigravity**、Codex、OpenCode Go、Grok、Grok Bot、Muse、Claude 或自定义平台，并直接在卡片上预览当前实时剩余额度与同步状态点。
- **Antigravity** 原生支持同卡双分组展示（`Gemini Models` + `Other Models`，各自含 5 小时与周额度 + 实时重置倒计时）；Codex 显示 5 小时 / 周窗口；OpenCode Go 显示 5 小时 / 周 / 月窗口；Grok / Grok Bot / Muse / Claude 支持周额度或钱包余额分离展示；自定义平台最多支持 6 个窗口（支持可选 `group` 分组）。
- 内置纯本地历史趋势面积图与可选预算提醒（默认关闭，仅记录本地成功快照，不联网、不估算金额）。
- 单独浮窗支持移动、最小化、关闭和左/右/上藏边。
- 多个卡片拖近后合成一个宿主窗口；管理中心或浮窗右键都可以按平台关闭，关闭到最后一张时会留下独立卡片，不会误关整组。
- 高 DPI 感知绘制，统一 Obsidian Glass 品牌 Squircle 图标底座与圆角胶囊渐变进度条。
- OpenCode Go 支持 Chrome 页面桥接；也可以一次配置后用后台同步脚本按约 60 秒更新。
- 通过管理中心添加其他平台：平台名称、英文标识、本地 JSON 路径和可选品牌图标都可自定义。
- macOS 预览版使用原生 SwiftUI 浮动面板，读取 `~/Library/Application Support/QuotaDock/providers.json`，不复用 Windows 的 PowerShell/WinForms 脚本。

## 安装

1. 使用上方深链下载 `QuotaDock-Setup-0.3.0.exe`，或打开 [Releases](https://github.com/BigQ749/quotadock/releases/latest)。
2. 同时下载同版本 `SHA256SUMS.txt` 并校验；**不要**下载 Source code 压缩包当作安装程序。
3. 若 SmartScreen 提示未知发布者：未签名预期行为（消除需代码签名证书）；核对哈希后点「更多信息」→「仍要运行」。
4. 运行安装器，按向导选择目录、阅读 MIT 许可证、快捷方式与开机启动。
5. 通过桌面/开始菜单快捷方式启动；安装目录里的 VBS 不需要手动操作。

第一次部署的用户强烈建议先看 [新手部署指南（实测经验版）](docs/deployment-guide.md)：里面包含环境检查、首次同步、关掉浏览器后的后台同步，以及 SmartScreen、PowerShell 5.1/7 兼容、“同步时间不更新”等真实踩坑的解决办法。

安装器由 `.github/workflows/release.yml` 在 Windows runner 上使用 Inno Setup 构建；安装器、便携 ZIP 和校验文件只放在 GitHub Releases，源码仓库不提交编译机的个人数据或历史下载包。

## 第一次配置额度数据

QuotaDock 的视图层不负责猜测平台接口。同步器或用户自己的合规脚本应把脱敏后的额度结果写入本地 JSON。公开仓库只提供虚构示例：

```powershell
$state = Join-Path $env:LOCALAPPDATA 'QuotaDock'
New-Item -ItemType Directory -Path $state -Force | Out-Null
Copy-Item .\examples\quota_sources.example.json (Join-Path $state 'quota_sources.json')
```

也可以通过环境变量指定数据源：

```powershell
$env:QUOTADOCK_CODEX_DATA = 'C:\path\to\codex.json'
$env:QUOTADOCK_GROK_DATA = 'C:\path\to\grok.json'
$env:QUOTADOCK_OPENCODE_DATA = 'C:\path\to\opencode_go.json'
```

统一数据结构示例（`updatedAt` / `lastSuccessAt` 表示最近一次成功；`lastAttemptAt` 表示最近一次尝试；失败不能覆盖成功时间）：

```json
{
  "title": "Claude Code",
  "badge": "本地同步",
  "updatedAt": "2026-01-01T00:00:00Z",
  "lastSuccessAt": "2026-01-01T00:00:00Z",
  "lastAttemptAt": "2026-01-01T00:00:05Z",
  "syncStatus": "success",
  "lastError": null,
  "windows": [
    {
      "label": "周额度",
      "remainingPercent": 75,
      "resetText": "示例：周六 12:00"
    }
  ]
}
```

同步失败、401/403、登录过期或页面结构变化时，应显示“同步失败”，保留最近一次有效额度，并单独显示“上次成功时间”；不能把失败尝试时间伪装成成功同步时间，也不能把错误伪装成 0% 额度。QuotaDock 启动器会为 Codex、Grok、OpenCode Go 同步器做单实例收敛，避免多个进程同时覆盖同一个 JSON。

## OpenCode Go

推荐使用 `opencode-go-quota-bridge`：它只匹配官方 workspace 页面，把额度数值发送到本机 `127.0.0.1`，不读取 Cookie、密码或 API Key。完整说明见 [`opencode-go-quota-bridge/README.md`](opencode-go-quota-bridge/README.md)。

如果希望关闭 Chrome 后仍能更新，可配置后台同步：

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\configure_opencode_go_background.ps1 -WorkspaceId wrk_xxx
```

脚本隐藏输入 `auth` Cookie，并使用当前 Windows 用户范围 DPAPI 加密保存。不要把 Cookie 粘贴到仓库、Issue、截图或聊天记录中。
0.1.5 起也兼容读取旧版 `%LOCALAPPDATA%\QuotaFusionDesktop\opencode_go_credentials.json`，升级后不需要立刻重复复制 Cookie。

## 更新机制

QuotaDock 的更新分成三步：

1. 启动时读取公开 `update-manifest.json`，默认 24 小时内不重复请求；清单不可用时再使用 GitHub API/VERSION 兜底。
2. 管理中心标题栏的 `↑ 检查更新` 可查看当前版本并立即检查一次，绕过本地检查缓存。
3. 发现更高版本后显示当前/最新版本；用户点击“立即更新”后，QuotaDock 下载 ZIP 更新包，校验清单中的 SHA-256，关闭当前进程、替换程序文件并自动重启。不会上传本地额度数据。

维护者只需同步修改 `VERSION`、运行更新包自检、提交匹配的 `vX.Y.Z` tag，工作流就会构建安装器、直接更新 ZIP、生成 SHA-256 文件并发布 Release。详细步骤见 [`docs/release.md`](docs/release.md)。

## 从源码运行与构建

```powershell
Set-Location .\quotadock
pwsh -NoProfile -ExecutionPolicy Bypass -File .\quota_center.ps1
```

本地构建需要 Inno Setup 6 的 `ISCC.exe`：

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\packaging\build.ps1 -Clean
```

提交前运行：

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\tests\selftest.ps1
```

macOS：

```bash
cd macos/QuotaDockMac
swift build -c release
.build/release/QuotaDock
```

## 架构与扩展

- [`quota_center.ps1`](quota_center.ps1)：平台选择、添加/删除自定义平台、托盘菜单和更新入口。
- [`quota_fusion_host.ps1`](quota_fusion_host.ps1)：唯一真实宿主窗口，负责卡片绘制、拖拽、融合、拆分、藏边和运行状态。
- [`launch_quota_small_widget.ps1`](launch_quota_small_widget.ps1)：启动平台同步器和宿主请求。
- [`opencode_go_background_sync.ps1`](opencode_go_background_sync.ps1)：可选的 OpenCode Go 后台同步。
- [`opencode-go-quota-bridge/`](opencode-go-quota-bridge/)：Chrome 页面桥接扩展。
- [`adapters/`](adapters/)：可选本机同步适配器（Grok Bot / Muse；Claude 为手动 JSON 约定）。
- [`macos/QuotaDockMac/`](macos/QuotaDockMac/)：macOS 原生 SwiftUI 菜单栏/浮动面板预览版。

先读 [`llms.txt`](llms.txt)、[`docs/architecture.md`](docs/architecture.md) 和 [`docs/provider-adapter.md`](docs/provider-adapter.md)，再修改项目。新增平台应优先新增适配器或本地 JSON 源，不要复制一套新的原生浮窗。
- [Grok Bot / Muse / Claude 内置平台](docs/providers-grokbot-muse-claude.md)

## 常见问题

请先看 [`docs/troubleshooting.md`](docs/troubleshooting.md)。常见根因包括：

- 管理中心显示与实际窗口不一致：检查宿主进程和 `%LOCALAPPDATA%\QuotaDock\host_state.json`。
- 右键菜单报错：重启当前 QuotaDock 宿主，确认使用同一版本脚本；不要同时运行旧版独立浮窗。
- OpenCode Go 不更新：检查扩展是否加载、后台凭据是否过期、接口是否返回 401/403，以及 `updatedAt` 是否变化。Windows 版会按约 60 秒启动一次短同步任务；macOS 预览版目前只读取本地快照，不会自动登录第三方平台。
- 字体或百分比模糊：确认 Windows 缩放设置和原生 DPI 感知是否被组织策略禁用。

## 贡献与安全

欢迎提交可复现的 Bug、脱敏日志和改进建议。请不要提交 Cookie、session token、API key、真实额度快照、个人绝对路径或含有桌面的截图；安全问题请按 [`SECURITY.md`](SECURITY.md) 联系。

代码采用 MIT License。第三方平台名称、商标和图标归各自权利人所有，详见 [`TRADEMARKS.md`](TRADEMARKS.md)。
