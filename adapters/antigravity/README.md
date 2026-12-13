# Antigravity 本地额度同步器

将本机运行的 Antigravity 额度（**Gemini Models** 与 **Other Models** 两个模型组，各自包含 5 小时额度与周额度）同步到 QuotaDock 的单张融合卡片中。

## 工作方式

- 自动从 `%USERPROFILE%\.gemini\antigravity\daemon\hub_*.json` 发现当前存活的 Antigravity 本地服务进程。
- 调用本地 `RetrieveUserQuotaSummary` 与 `GetUserStatus` 接口读取各模型组剩余百分比、重置时间和套餐名称。
- 脱敏后原子写入 `%LOCALAPPDATA%\QuotaDock\custom-data\antigravity.json`，不保存任何 CSRF Token、邮箱或原始响应。
- 当 Antigravity 未运行时保留上一次有效额度，仅更新状态提示。

## 命令

```powershell
# 解析器自测
python .\adapters\antigravity\monitor.py --self-test

# 单次同步
python .\adapters\antigravity\monitor.py --sync-once

# 后台循环同步（默认每 60 秒）
pythonw .\adapters\antigravity\monitor.py --sync-only
```
