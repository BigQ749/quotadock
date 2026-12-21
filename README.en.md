<p align="right">
  <a href="./README.md">简体中文</a> · <strong>English</strong> · <a href="./llms.txt">llms.txt (For Agents)</a> · <a href="https://bigq749.github.io/#quotadock">Showcase</a>
</p>

<p align="center">
  <img src="./assets/readme/hero.png" width="100%" alt="QuotaDock: Obsidian Glass desktop AI quota overlay for Antigravity, Codex, OpenCode Go, Grok, DeepSeek, Muse, Claude, and custom providers.">
</p>

# QuotaDock

[![Release](https://img.shields.io/github/v/release/BigQ749/quotadock?display_name=tag&sort=semver)](https://github.com/BigQ749/quotadock/releases/latest)
[![Build](https://img.shields.io/github/actions/workflow/status/BigQ749/quotadock/release.yml?label=Release%20CI)](https://github.com/BigQ749/quotadock/actions)
[![License: MIT](https://img.shields.io/github/license/BigQ749/quotadock)](LICENSE)
[![Windows](https://img.shields.io/badge/Windows-10%2F11-0078D4)](docs/download.md)
[![macOS](https://img.shields.io/badge/macOS-13%2B%20Preview-111111)](docs/macos.md)

**Local-first, composable Obsidian Glass desktop floating overlay for AI coding & chat quotas.**  
Keep **Antigravity** (Gemini Models + Other Models dual-group 5h/weekly card), **Codex**, **OpenCode Go**, **Grok**, **Grok Bot**, **Muse**, **Claude**, and custom JSON providers pinned cleanly at the edge of your desktop—independent or drag-merged into a single unified window.

> **TL;DR (For Humans & AI Agents)**
> - **What it solves:** Never get blindsided by a 5-hour or weekly AI quota limit while coding.
> - **Privacy & security:** 100% local-first. Zero telemetry, zero cloud relay. UI reads local JSON snapshots; optional credentials are DPAPI-encrypted per Windows user.
> - **Platforms:** Windows 10/11 (installer + portable ZIP, PowerShell 5.1+ / 7+, no admin required) & macOS 13+ Apple Silicon native SwiftUI preview.
> - **Download latest (`v0.3.0`):** [Windows Installer](https://github.com/BigQ749/quotadock/releases/latest/download/QuotaDock-Setup-0.3.0.exe) · [Windows Portable ZIP](https://github.com/BigQ749/quotadock/releases/latest/download/QuotaDock-v0.3.0.zip) · [macOS Preview ZIP](https://github.com/BigQ749/quotadock/releases/latest/download/QuotaDock-macOS-v0.3.0.zip) · [SHA256SUMS.txt](https://github.com/BigQ749/quotadock/releases/latest)

---

## Visual Preview

### Fused Floating Overlay · Obsidian Glass (with Antigravity Dual-Group Card)
![QuotaDock Fused Overlay](docs/images/quotadock-floaters.png)

### Management Center (Live Remaining Pills) & Local Trend Insights
<table>
  <tr>
    <td width="52%" valign="top"><img src="docs/images/quotadock-center.png" alt="QuotaDock Management Center" width="100%"></td>
    <td width="48%" valign="top"><img src="docs/images/quotadock-insights.png" alt="Local Quota Trends & Budget Alerts" width="100%"></td>
  </tr>
</table>

---

## Quick Download & Install

| Platform | Package | Status | Notes |
| --- | --- | --- | --- |
| **Windows 10/11 (x64 / x86)** | [`QuotaDock-Setup-0.3.0.exe`](https://github.com/BigQ749/quotadock/releases/latest/download/QuotaDock-Setup-0.3.0.exe) | ✅ Primary | Per-user Inno Setup installer; no admin required; PowerShell 5.1+ (7+ recommended) |
| **Windows Portable / Update** | [`QuotaDock-v0.3.0.zip`](https://github.com/BigQ749/quotadock/releases/latest/download/QuotaDock-v0.3.0.zip) | ✅ Primary | Extract and run `launch_quota_center.vbs`, or used by in-app updater |
| **macOS 13+ Apple Silicon** | [`QuotaDock-macOS-v0.3.0.zip`](https://github.com/BigQ749/quotadock/releases/latest/download/QuotaDock-macOS-v0.3.0.zip) | 🧪 Preview | Native SwiftUI menu-bar & floating panel reading local `providers.json` |
| **Windows ARM64 / macOS Intel / Linux** | — | ⚠️ Not packaged | Not officially built or verified yet |

> **Verification & SmartScreen note:** The Windows installer is currently unsigned. Verify `SHA256SUMS.txt` on the [Releases page](https://github.com/BigQ749/quotadock/releases/latest) before clicking **More info → Run anyway**. Do **not** download GitHub's auto-generated `Source code (zip)` as an installer.

---

## Key Capabilities

| Feature | Details |
| --- | --- |
| **Obsidian Glass Design** | Deep-space vertical gradients, 1px top glass highlight, unified squircle brand marks, semantic breathing status dots, and pill-shaped progress bars. |
| **Single, Dual-Group, or Fused Cards** | Drag floating cards close together to snap-fuse them into one real movable host window; drag a card out to split. Native **Antigravity** 2×2 dual-group card (`Gemini Models` + `Other Models`). |
| **Live Center Previews & Local Trends** | See live remaining percentages and sync health directly inside Management Center without opening floaters, plus local-only historical area charts and optional budget alerts. |
| **3-Edge Auto-Hide** | Auto-hide cleanly on left, right, or top screen edges with a fixed peek handle (bottom edge intentionally excluded to avoid taskbar collisions). |
| **Fail-Closed Data Contract** | Sync errors (401/403/network) show an explicit error state while preserving the last verified snapshot—never turning parse failures into a fake `0%`. |
| **Custom JSON Providers** | Add any local script or adapter writing up to 6 windows (with optional `group` labels) into a standard JSON file. See [`docs/provider-adapter.md`](docs/provider-adapter.md). |
| **User-Controlled Updates** | Checks public `update-manifest.json` at most once per 24h (or on demand via `↑ Check Updates`), verifies SHA-256, and swaps files locally only after explicit confirmation. |

---

## Run from Source & Verify

```powershell
git clone https://github.com/BigQ749/quotadock.git
cd quotadock

# Launch Management Center (Windows PowerShell 5.1+ or pwsh 7+)
pwsh -NoProfile -ExecutionPolicy Bypass -File .\quota_center.ps1

# Run full automated self-test & privacy scan
pwsh -NoProfile -ExecutionPolicy Bypass -File .\tests\selftest.ps1
```

macOS preview from source:

```bash
cd macos/QuotaDockMac
swift build -c release
.build/release/QuotaDock
```

---

## Frequently Asked Questions (FAQ)

- **Does QuotaDock send my cookies, API keys, or usage data to any external server?**  
  No. QuotaDock has zero telemetry and no backend server. Optional background credentials are encrypted locally via Windows DPAPI (`%LOCALAPPDATA%\QuotaDock`). See [`docs/privacy.md`](docs/privacy.md).
- **Can I monitor custom AI providers not built in?**  
  Yes. Open Management Center → **Add Provider**, point it to any local JSON file following `quota_data_contract.ps1`, and choose a custom icon.
- **What happened to `codex-quota-desktop` and `grok-weekly-quota-widget`?**  
  Both legacy standalone widgets have been merged into QuotaDock and archived. Use QuotaDock going forward.

---

## Documentation & Agent Resources

- Machine-readable index: [`llms.txt`](llms.txt)
- Chinese documentation: [`README.md`](README.md)
- First-time setup guide: [`docs/deployment-guide.md`](docs/deployment-guide.md)
- Provider adapter spec: [`docs/provider-adapter.md`](docs/provider-adapter.md)
- Architecture & troubleshooting: [`docs/architecture.md`](docs/architecture.md) · [`docs/troubleshooting.md`](docs/troubleshooting.md)
- Security & Trademarks: [`SECURITY.md`](SECURITY.md) · [`TRADEMARKS.md`](TRADEMARKS.md)

Licensed under the [MIT License](LICENSE). Built by [Saijun Qi (BigQ749)](https://bigq749.github.io).
