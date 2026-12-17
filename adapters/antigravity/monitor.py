#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Sync local Antigravity quota (Gemini Models + Other Models) into QuotaDock.

Discovers the active Antigravity language server from
%USERPROFILE%\\.gemini\\antigravity\\daemon\\hub_*.json (checking live PIDs)
and queries the local Connect HTTP+JSON endpoints:
  - /exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary
  - /exa.language_server_pb.LanguageServerService/GetUserStatus (plan badge / fallback)

Writes sanitized quota percentages and reset timestamps only into
%LOCALAPPDATA%\\QuotaDock\\custom-data\\antigravity.json. Never writes tokens or PII.
"""
from __future__ import annotations

import argparse
import glob
import json
import math
import os
import ssl
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

STATE = Path(os.environ.get("LOCALAPPDATA", str(Path.home()))) / "QuotaDock"
OUT = Path(
    os.environ.get(
        "QUOTADOCK_ANTIGRAVITY_DATA",
        str(STATE / "custom-data" / "antigravity.json"),
    )
)
LOCK = STATE / "antigravity-sync.lock"
DAEMON_DIR = Path(
    os.environ.get(
        "ANTIGRAVITY_DAEMON_DIR",
        str(Path.home() / ".gemini" / "antigravity" / "daemon"),
    )
)
POLL_SEC = int(os.environ.get("QUOTADOCK_ANTIGRAVITY_POLL_SEC", "60"))
BACKOFF_STEPS = (15, 30, 60, 120)

SUMMARY_PATH = "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
STATUS_PATH = "/exa.language_server_pb.LanguageServerService/GetUserStatus"


def iso_now() -> str:
    return datetime.now().astimezone().isoformat(timespec="seconds")


def load_json(path: Path) -> dict[str, Any]:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return {}


def atomic_write(path: Path, payload: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(path)


def pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        import ctypes

        handle = ctypes.windll.kernel32.OpenProcess(0x1000, False, pid)
        if handle:
            # Verify exit code is STILL_ACTIVE (259) so zombie handles don't look alive.
            exit_code = ctypes.c_ulong(0)
            ok = ctypes.windll.kernel32.GetExitCodeProcess(handle, ctypes.byref(exit_code))
            ctypes.windll.kernel32.CloseHandle(handle)
            return bool(ok and exit_code.value == 259)
        if ctypes.windll.kernel32.GetLastError() == 5:
            return True
        return False
    except Exception:
        return False


def discover_hubs() -> list[dict[str, Any]]:
    """Return active Antigravity language server hub descriptors, newest first."""
    hubs: list[dict[str, Any]] = []
    if DAEMON_DIR.exists():
        pattern = str(DAEMON_DIR / "hub_*.json")
        files = sorted(glob.glob(pattern), key=lambda p: os.path.getmtime(p), reverse=True)
        for fp in files:
            try:
                data = json.loads(Path(fp).read_text(encoding="utf-8"))
            except Exception:
                continue
            if not isinstance(data, dict):
                continue
            pid = data.get("pid")
            csrf = data.get("csrfToken")
            http_port = data.get("httpPort")
            https_port = data.get("httpsPort")
            if not isinstance(csrf, str) or not csrf.strip():
                continue
            if not (isinstance(http_port, int) or isinstance(https_port, int)):
                continue
            if isinstance(pid, int) and not pid_alive(pid):
                continue
            hubs.append(
                {
                    "pid": pid,
                    "httpPort": http_port,
                    "httpsPort": https_port,
                    "csrfToken": csrf.strip(),
                    "lsVersion": str(data.get("lsVersion") or ""),
                }
            )

    # Optional environment fallback (e.g. inside Antigravity shell)
    env_addr = os.environ.get("ANTIGRAVITY_LS_ADDRESS", "").strip()
    env_csrf = os.environ.get("ANTIGRAVITY_CSRF_TOKEN", "").strip()
    if env_addr and env_csrf:
        hubs.append(
            {
                "pid": 0,
                "address": env_addr,
                "csrfToken": env_csrf,
                "lsVersion": "",
            }
        )
    return hubs


def call_ls(hub: dict[str, Any], path: str, timeout: float = 8.0) -> tuple[int | None, dict[str, Any] | None, str]:
    csrf = hub["csrfToken"]
    headers = {
        "Content-Type": "application/json",
        "Connect-Protocol-Version": "1",
        "X-Codeium-Csrf-Token": csrf,
        "x-antigravity-csrf-token": csrf,
    }
    urls: list[tuple[str, ssl.SSLContext | None]] = []
    if hub.get("address"):
        urls.append((f"http://{hub['address']}{path}", None))
    if hub.get("httpPort"):
        urls.append((f"http://127.0.0.1:{hub['httpPort']}{path}", None))
    if hub.get("httpsPort"):
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        urls.append((f"https://127.0.0.1:{hub['httpsPort']}{path}", ctx))

    last_err = "no port"
    last_status: int | None = None
    for url, ctx in urls:
        req = urllib.request.Request(url, data=b"{}", headers=headers, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
                raw = resp.read().decode("utf-8", errors="replace")
                status = resp.status
            try:
                return status, json.loads(raw), ""
            except Exception:
                return status, None, "unreadable json"
        except urllib.error.HTTPError as exc:
            last_status = exc.code
            last_err = f"HTTP {exc.code}"
        except Exception as exc:
            last_err = f"{type(exc).__name__}"
    return last_status, None, last_err


def parse_iso_dt(value: Any) -> datetime | None:
    if not isinstance(value, str) or not value.strip():
        return None
    text = value.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(text)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt
    except Exception:
        return None


def format_reset_text(reset_at: str | None, remaining_pct: float | None, now: datetime | None = None) -> str:
    dt = parse_iso_dt(reset_at)
    if dt is None:
        if remaining_pct is not None and remaining_pct >= 99.95:
            return "满额"
        return "重置时间未知"
    ref = now or datetime.now(timezone.utc)
    left = int(math.ceil((dt - ref).total_seconds()))
    if left <= 0:
        return "正在重置"
    days = left // 86400
    hours = (left % 86400) // 3600
    minutes = (left % 3600) // 60
    if days > 0:
        if hours > 0:
            return f"约 {days}天 {hours}小时后重置"
        return f"约 {days}天后重置"
    if hours > 0:
        return f"约 {hours}小时 {minutes}分钟后重置"
    if minutes > 0:
        return f"约 {minutes}分钟后重置"
    return f"约 {left}秒后重置"


def classify_group(display_name: str, buckets: list[dict[str, Any]]) -> tuple[int, str]:
    name_l = (display_name or "").lower()
    bucket_ids = " ".join(str(b.get("bucketId") or "").lower() for b in buckets)
    if "gemini" in name_l or "gemini" in bucket_ids:
        return 0, "Gemini Models"
    if any(k in name_l for k in ("claude", "gpt", "other", "third", "3p")) or "3p" in bucket_ids:
        return 1, "Other Models"
    return 2, display_name.strip() or "Other Models"


def classify_window(bucket: dict[str, Any]) -> tuple[int, str, str]:
    win = str(bucket.get("window") or "").strip().lower()
    bid = str(bucket.get("bucketId") or "").strip().lower()
    dname = str(bucket.get("displayName") or "").strip().lower()
    if win in ("5h", "five_hour", "5_hour") or bid.endswith("-5h") or "five hour" in dname or "5-hour" in dname:
        return 0, "5h", "5 小时"
    if win in ("weekly", "week", "7d") or bid.endswith("-weekly") or "weekly" in dname:
        return 1, "weekly", "周额度"
    if win in ("monthly", "month") or "monthly" in dname:
        return 2, "monthly", "月额度"
    return 3, win or "quota", bucket.get("displayName") or "额度"


def extract_remaining_percent(bucket: dict[str, Any]) -> float | None:
    if "remainingFraction" in bucket and bucket["remainingFraction"] is not None:
        try:
            frac = float(bucket["remainingFraction"])
            frac = max(0.0, min(1.0, frac))
            return round(frac * 100.0, 1)
        except Exception:
            return None
    # Proto3 omits float 0.0 when serialized to JSON; if resetTime is present, quota is 0%.
    if bucket.get("resetTime"):
        return 0.0
    return None


def parse_quota_summary(data: dict[str, Any], now: datetime | None = None) -> list[dict[str, Any]]:
    resp = data.get("response") if isinstance(data.get("response"), dict) else data
    groups = resp.get("groups") if isinstance(resp, dict) else None
    if not isinstance(groups, list) or not groups:
        return []

    parsed_groups: list[tuple[int, str, list[dict[str, Any]]]] = []
    for grp in groups:
        if not isinstance(grp, dict):
            continue
        raw_buckets = [b for b in (grp.get("buckets") or []) if isinstance(b, dict)]
        if not raw_buckets:
            continue
        g_order, g_label = classify_group(str(grp.get("displayName") or ""), raw_buckets)
        parsed_buckets: list[tuple[int, dict[str, Any]]] = []
        for b in raw_buckets:
            w_order, w_kind, w_label = classify_window(b)
            pct = extract_remaining_percent(b)
            reset_at = b.get("resetTime") if isinstance(b.get("resetTime"), str) else None
            entry: dict[str, Any] = {
                "group": g_label,
                "kind": w_kind,
                "label": w_label,
                "remainingPercent": pct,
                "resetAt": reset_at,
                "resetText": format_reset_text(reset_at, pct, now=now),
            }
            parsed_buckets.append((w_order, entry))
        parsed_buckets.sort(key=lambda item: item[0])
        parsed_groups.append((g_order, g_label, [item[1] for item in parsed_buckets]))

    parsed_groups.sort(key=lambda item: item[0])
    windows: list[dict[str, Any]] = []
    for _, _, items in parsed_groups:
        windows.extend(items)
    return windows


def parse_user_status_fallback(data: dict[str, Any], now: datetime | None = None) -> list[dict[str, Any]]:
    us = data.get("userStatus") if isinstance(data.get("userStatus"), dict) else {}
    configs = (us.get("cascadeModelConfigData") or {}).get("clientModelConfigs") or []
    if not isinstance(configs, list):
        return []

    buckets: dict[str, tuple[float | None, str | None]] = {}
    for cfg in configs:
        if not isinstance(cfg, dict):
            continue
        label = str(cfg.get("label") or "")
        qinfo = cfg.get("quotaInfo")
        if not isinstance(qinfo, dict):
            continue
        group_name = "Gemini Models" if ("gemini" in label.lower() or "orchestrator" in label.lower()) else "Other Models"
        pct = extract_remaining_percent(qinfo)
        reset_at = qinfo.get("resetTime") if isinstance(qinfo.get("resetTime"), str) else None
        prev = buckets.get(group_name)
        if prev is None or (pct is not None and (prev[0] is None or pct < prev[0])):
            buckets[group_name] = (pct, reset_at)

    windows: list[dict[str, Any]] = []
    for group_name in ("Gemini Models", "Other Models"):
        if group_name in buckets:
            pct, reset_at = buckets[group_name]
            windows.append(
                {
                    "group": group_name,
                    "kind": "5h",
                    "label": "5 小时",
                    "remainingPercent": pct,
                    "resetAt": reset_at,
                    "resetText": format_reset_text(reset_at, pct, now=now),
                }
            )
    return windows


def extract_plan_name(status_data: dict[str, Any] | None) -> str:
    if not isinstance(status_data, dict):
        return ""
    us = status_data.get("userStatus")
    if not isinstance(us, dict):
        return ""
    ps = us.get("planStatus")
    if not isinstance(ps, dict):
        return ""
    pi = ps.get("planInfo")
    if not isinstance(pi, dict):
        return ""
    plan = str(pi.get("planName") or "").strip()
    return plan


def write_success(windows: list[dict[str, Any]], plan_name: str = "") -> None:
    now = iso_now()
    hhmmss = datetime.now().astimezone().strftime("%H:%M:%S")
    badge = f"{plan_name} · 本地同步" if plan_name else "本地同步"
    payload = {
        "title": "Antigravity",
        "badge": badge,
        "status": f"已同步 {hhmmss}",
        "updatedAt": now,
        "lastSuccessAt": now,
        "lastAttemptAt": now,
        "syncStatus": "success",
        "lastError": None,
        "source": "antigravity-local-hub",
        "windows": windows,
    }
    atomic_write(OUT, payload)


def write_failure(err: str) -> None:
    prev = load_json(OUT)
    now = iso_now()
    hhmm = datetime.now().astimezone().strftime("%H:%M")
    windows = prev.get("windows") if isinstance(prev.get("windows"), list) and prev.get("windows") else [
        {"group": "Gemini Models", "kind": "5h", "label": "5 小时", "remainingPercent": None, "resetText": "等待同步"},
        {"group": "Gemini Models", "kind": "weekly", "label": "周额度", "remainingPercent": None, "resetText": "等待同步"},
        {"group": "Other Models", "kind": "5h", "label": "5 小时", "remainingPercent": None, "resetText": "等待同步"},
        {"group": "Other Models", "kind": "weekly", "label": "周额度", "remainingPercent": None, "resetText": "等待同步"},
    ]
    payload = {
        "title": prev.get("title") or "Antigravity",
        "badge": prev.get("badge") or "本地同步",
        "status": f"同步失败 {hhmm}",
        "updatedAt": prev.get("updatedAt"),
        "lastSuccessAt": prev.get("lastSuccessAt"),
        "lastAttemptAt": now,
        "syncStatus": "error",
        "lastError": err,
        "source": prev.get("source") or "antigravity-local-hub",
        "windows": windows,
    }
    atomic_write(OUT, payload)


def sync_once() -> int:
    hubs = discover_hubs()
    if not hubs:
        write_failure("Antigravity 未运行")
        return 2

    last_err = "无法连接本地服务"
    for hub in hubs:
        status_code, summary_data, err = call_ls(hub, SUMMARY_PATH)
        windows: list[dict[str, Any]] = []
        if status_code == 200 and isinstance(summary_data, dict):
            windows = parse_quota_summary(summary_data)

        u_code, user_status_data, u_err = call_ls(hub, STATUS_PATH)
        plan_name = extract_plan_name(user_status_data) if u_code == 200 else ""

        if not windows and u_code == 200 and isinstance(user_status_data, dict):
            windows = parse_user_status_fallback(user_status_data)

        if windows:
            write_success(windows, plan_name=plan_name)
            return 0

        last_err = err or u_err or f"HTTP {status_code or u_code}"

    write_failure(last_err)
    return 3


def clear_stale_lock() -> None:
    if not LOCK.exists():
        return
    try:
        text = LOCK.read_text(encoding="utf-8").strip()
        old_pid = int(text.split()[0])
    except Exception:
        try:
            LOCK.unlink(missing_ok=True)
        except Exception:
            pass
        return
    if not pid_alive(old_pid):
        try:
            LOCK.unlink(missing_ok=True)
        except Exception:
            pass


def acquire_lock():
    LOCK.parent.mkdir(parents=True, exist_ok=True)
    clear_stale_lock()
    for _ in range(2):
        handle = LOCK.open("a+", encoding="utf-8")
        try:
            import msvcrt

            handle.seek(0)
            handle.truncate()
            handle.write(str(os.getpid()))
            handle.flush()
            handle.seek(0)
            msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
            return handle
        except Exception:
            try:
                handle.close()
            except Exception:
                pass
            clear_stale_lock()
    return None


def next_backoff(fail_streak: int) -> int:
    idx = min(max(fail_streak - 1, 0), len(BACKOFF_STEPS) - 1)
    return BACKOFF_STEPS[idx]


def run_self_test() -> int:
    ref = datetime(2026, 12, 12, 8, 45, 0, tzinfo=timezone.utc)
    fixture = {
        "response": {
            "groups": [
                {
                    "displayName": "Claude and GPT models",
                    "buckets": [
                        {"bucketId": "3p-weekly", "window": "weekly", "remainingFraction": 1},
                        {"bucketId": "3p-5h", "window": "5h", "resetTime": "2026-12-12T10:45:00Z"},
                    ],
                },
                {
                    "displayName": "Gemini Models",
                    "buckets": [
                        {
                            "bucketId": "gemini-weekly",
                            "window": "weekly",
                            "remainingFraction": 0.987,
                            "resetTime": "2026-12-19T08:45:00Z",
                        },
                        {
                            "bucketId": "gemini-5h",
                            "window": "5h",
                            "remainingFraction": 0.752,
                            "resetTime": "2026-12-12T12:15:00Z",
                        },
                    ],
                },
            ]
        }
    }
    windows = parse_quota_summary(fixture, now=ref)
    assert len(windows) == 4, f"expected 4 windows, got {len(windows)}"
    assert [w["group"] for w in windows] == [
        "Gemini Models",
        "Gemini Models",
        "Other Models",
        "Other Models",
    ], f"unexpected group order: {windows}"
    assert [w["label"] for w in windows] == ["5 小时", "周额度", "5 小时", "周额度"]
    assert windows[0]["remainingPercent"] == 75.2
    assert windows[1]["remainingPercent"] == 98.7
    # Proto3 omitted 0.0 with resetTime -> 0.0%
    assert windows[2]["remainingPercent"] == 0.0
    assert windows[3]["remainingPercent"] == 100.0
    assert windows[3]["resetText"] == "满额"
    assert "3小时 30分钟" in windows[0]["resetText"]
    assert "7天后重置" in windows[1]["resetText"]
    print("ANTIGRAVITY_ADAPTER_SELFTEST_PASS")
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Sync Antigravity quota for QuotaDock")
    parser.add_argument("--sync-once", action="store_true")
    parser.add_argument("--sync-only", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_test()

    if args.sync_only:
        lock = acquire_lock()
        if lock is None:
            return 0
        fail_streak = 0
        try:
            while True:
                try:
                    rc = sync_once()
                except Exception as exc:
                    try:
                        write_failure(f"loop error: {type(exc).__name__}")
                    except Exception:
                        pass
                    rc = 99
                if rc == 0:
                    fail_streak = 0
                    sleep_for = POLL_SEC
                else:
                    fail_streak += 1
                    sleep_for = next_backoff(fail_streak)
                time.sleep(sleep_for)
        finally:
            try:
                lock.close()
            except Exception:
                pass
            try:
                if LOCK.exists():
                    LOCK.unlink(missing_ok=True)
            except Exception:
                pass
        return 0

    return sync_once()


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
