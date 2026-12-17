#!/usr/bin/env python3
"""Sync Muse.ai weekly usage into QuotaDock custom-data/muse.json.

Hardened for weekly quota resets: never exit the poll loop on transient/auth
failures; clear stale Next-Action id and rediscover; NEED_LOGIN keeps retrying;
stale-lock reclaim; capped exponential backoff; default poll 60s.

Discovery follows Turbopack lazy chunk maps so fetchSubscriptionAction is found
even when it lives outside the initial homepage/settings bundle.
"""
from __future__ import annotations

import argparse
import base64
import ctypes
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
from ctypes import wintypes
from datetime import datetime, timezone
from pathlib import Path

UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
)
STATE = Path(os.environ.get("LOCALAPPDATA", str(Path.home()))) / "QuotaDock"
CRED = STATE / "muse_credentials.json"
OUT = Path(
    os.environ.get(
        "QUOTADOCK_MUSE_DATA",
        str(STATE / "custom-data" / "muse.json"),
    )
)
CACHE = STATE / "muse-sync-state.json"
LOCK = STATE / "muse-sync.lock"
# Updated 2026-10-15 after Muse/Hatch redeploy; fetchSubscriptionAction id refreshed.
# Fixed 2026-10-12: nonlocal lazy_extra in scan_list (UnboundLocalError broke rediscovery).
KNOWN_ACTION = "4029ac5c4bd03136487d91ebde5de39c64b35229b4"
POLL_SEC = int(os.environ.get("QUOTADOCK_MUSE_POLL_SEC", "60"))
BACKOFF_STEPS = (60, 120, 300)
REMAINING_JUMP_THRESHOLD = 15
BASE = "https://muse.ai"


class DATA_BLOB(ctypes.Structure):
    _fields_ = [("cbData", wintypes.DWORD), ("pbData", ctypes.POINTER(ctypes.c_char))]


def unprotect(b64: str) -> str:
    raw = base64.b64decode(b64)
    bi = DATA_BLOB(len(raw), ctypes.create_string_buffer(raw, len(raw)))
    bo = DATA_BLOB()
    if not ctypes.windll.crypt32.CryptUnprotectData(
        ctypes.byref(bi), None, None, None, None, 0, ctypes.byref(bo)
    ):
        raise OSError("DPAPI unprotect failed")
    try:
        return ctypes.string_at(bo.pbData, bo.cbData).decode("utf-8")
    finally:
        ctypes.windll.kernel32.LocalFree(bo.pbData)


def load_cookie() -> str:
    """Re-read DPAPI cookie every call — cookie may be refreshed by the user."""
    data = json.loads(CRED.read_text(encoding="utf-8"))
    return unprotect(data["cookieDpapi"])


def load_action() -> str | None:
    if CACHE.exists():
        try:
            return json.loads(CACHE.read_text(encoding="utf-8")).get("actionId")
        except Exception:
            return None
    return None


def save_action(action_id: str) -> None:
    CACHE.parent.mkdir(parents=True, exist_ok=True)
    CACHE.write_text(json.dumps({"actionId": action_id}, indent=2), encoding="utf-8")


def clear_action() -> None:
    """Drop cached Next-Action id so the next cycle rediscovers."""
    try:
        if CACHE.exists():
            CACHE.unlink()
    except Exception:
        pass


def http(url: str, cookie: str, data: bytes | None = None, headers: dict | None = None, method: str | None = None):
    h = {"User-Agent": UA, "Cookie": cookie}
    if headers:
        h.update(headers)
    req = urllib.request.Request(url, data=data, headers=h, method=method)
    # Muse/CDN occasionally drops TLS mid-read (UNEXPECTED_EOF). Retry briefly
    # so a single blip does not flip QuotaDock to sync-fail + backoff.
    last_err: Exception | None = None
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=45) as resp:
                return (
                    resp.geturl(),
                    resp.status,
                    resp.read().decode("utf-8", errors="replace"),
                    dict(resp.headers),
                )
        except urllib.error.HTTPError:
            raise
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            last_err = e
            if attempt < 2:
                time.sleep(1.5 * (attempt + 1))
                continue
            raise
    raise last_err  # pragma: no cover


def post_action(cookie: str, action_id: str) -> tuple[int, str]:
    body = json.dumps([{"includeAgreement": True}]).encode("utf-8")
    try:
        _, status, text, _ = http(
            f"{BASE}/",
            cookie,
            data=body,
            method="POST",
            headers={
                "Content-Type": "text/plain;charset=UTF-8",
                "Accept": "text/x-component",
                "Next-Action": action_id,
                "Origin": BASE,
                "Referer": f"{BASE}/subscriptions",
                "Sec-Fetch-Dest": "empty",
                "Sec-Fetch-Mode": "cors",
                "Sec-Fetch-Site": "same-origin",
            },
        )
        return status, text
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", errors="replace")


_ACTION_PATTERNS = [
    re.compile(
        r'createServerReference\)?\("([a-f0-9]+)"[^"]*"fetchSubscriptionAction"',
        re.S,
    ),
    re.compile(
        r'createServerReference\)?\("([a-f0-9]+)".{0,200}fetchSubscriptionAction',
        re.S,
    ),
    re.compile(
        r'fetchSubscriptionAction["\']?\s*,\s*["\']?0["\']?\s*,\s*\([^)]*createServerReference\)?\("([a-f0-9]+)"',
        re.S,
    ),
]


def _extract_action_id(body: str) -> str | None:
    for pat in _ACTION_PATTERNS:
        m = pat.search(body)
        if m:
            return m.group(1)
    if "fetchSubscriptionAction" in body:
        m2 = re.search(
            r'createServerReference\)?\("([a-f0-9]{32,})"',
            body,
        )
        # Prefer id that appears near the action name
        for m in re.finditer(
            r'createServerReference\)?\("([a-f0-9]{32,})"[^"]{0,8}"([^"]+)"',
            body,
        ):
            if m.group(2) == "fetchSubscriptionAction":
                return m.group(1)
        # Fallback: hex immediately before the name within 80 chars
        m3 = re.search(
            r'"([a-f0-9]{40,})"[\s\S]{0,80}fetchSubscriptionAction',
            body,
        )
        if m3:
            return m3.group(1)
        if m2:
            return m2.group(1)
    return None


def _collect_chunk_paths(html: str) -> set[str]:
    return set(re.findall(r"/_next/static/chunks/[^\"'?]+\.js", html))


def _lazy_chunks_from_map(body: str) -> set[str]:
    """Turbopack async maps reference more chunks as static/chunks/NAME.js."""
    found = set()
    for name in re.findall(r'static/chunks/([a-zA-Z0-9_-]+\.js)', body):
        found.add(f"/_next/static/chunks/{name}")
    return found


def discover_action(cookie: str) -> str | None:
    """Scan homepage/settings + Turbopack lazy maps for fetchSubscriptionAction."""
    final, _, html, _ = http(f"{BASE}/", cookie)
    if "auth.muse.ai" in final:
        raise RuntimeError("NEED_LOGIN")
    chunks = _collect_chunk_paths(html)
    for path in ("/settings", "/subscriptions", "/settings/usage", "/settings/billing"):
        try:
            _, _, html2, _ = http(f"{BASE}{path}", cookie)
            chunks |= _collect_chunk_paths(html2)
        except Exception:
            pass

    # First pass: initial bundles; queue lazy map targets for a second pass.
    pending = sorted(chunks)
    seen: set[str] = set()
    lazy_extra: set[str] = set()
    checked = 0
    max_check = 300

    def scan_list(paths: list[str], follow_maps: bool) -> str | None:
        nonlocal checked, lazy_extra
        for c in paths:
            if c in seen:
                continue
            seen.add(c)
            if checked >= max_check:
                break
            try:
                req = urllib.request.Request(f"{BASE}{c}", headers={"User-Agent": UA})
                with urllib.request.urlopen(req, timeout=30) as resp:
                    body = resp.read().decode("utf-8", errors="replace")
            except Exception:
                continue
            checked += 1
            action = _extract_action_id(body)
            if action:
                return action
            if follow_maps and ("static/chunks/" in body) and (
                "fetchSubscription" in body
                or "434304" in body
                or "createServerReference" in body
                or re.search(r"\d{5,6},s=>\{s\.v", body)
            ):
                lazy_extra |= _lazy_chunks_from_map(body)
            # Always expand maps that mention subscription-related module loads
            if follow_maps and "fetchSubscriptionAction" in body:
                lazy_extra |= _lazy_chunks_from_map(body)
            if follow_maps and "static/chunks/" in body and re.search(
                r"subscription|Subscription", body
            ):
                # Narrow: only pull chunk names near subscription keywords
                for m in re.finditer(
                    r'static/chunks/([a-zA-Z0-9_-]+\.js)',
                    body,
                ):
                    start = max(0, m.start() - 200)
                    end = min(len(body), m.end() + 200)
                    window = body[start:end]
                    if re.search(r"[Ss]ubscription|434304|preloadHatchSettings", window):
                        lazy_extra.add(f"/_next/static/chunks/{m.group(1)}")
        return None

    found = scan_list(pending, follow_maps=True)
    if found:
        return found

    # Broader: any turbopack map chunk (contains many static/chunks refs)
    map_like = []
    for c in list(seen):
        # re-fetch is wasteful; instead use lazy_extra already collected.
        pass
    # If we didn't collect enough, pull ALL map targets from any downloaded map-like
    # by doing a second HTML/chunk sweep limited to map files we can identify cheaply.
    # Re-scan homepage chunks that are small module tables.
    for c in pending:
        if checked >= max_check:
            break
        if c in seen:
            # already scanned; if it was a map we may have extras
            continue
    # Always try known settings preload chunks pattern from map expansion
    if not lazy_extra:
        # Force-open likely map chunk: any chunk with many static/chunks refs
        for c in pending[:80]:
            if checked >= max_check:
                break
            try:
                req = urllib.request.Request(f"{BASE}{c}", headers={"User-Agent": UA})
                with urllib.request.urlopen(req, timeout=30) as resp:
                    body = resp.read().decode("utf-8", errors="replace")
            except Exception:
                continue
            checked += 1
            seen.add(c)
            action = _extract_action_id(body)
            if action:
                return action
            refs = _lazy_chunks_from_map(body)
            if len(refs) >= 10:
                lazy_extra |= refs

    found = scan_list(sorted(lazy_extra - seen), follow_maps=False)
    if found:
        return found

    # Last resort: if map dumped hundreds of chunks, prioritize names we saw near settings
    remaining = sorted(lazy_extra - seen)
    # Prefer shorter / recently-patterned settings chunks by scanning all remaining up to cap
    return scan_list(remaining, follow_maps=False)


def parse_subscription(text: str) -> dict:
    payload = None
    for line in text.splitlines():
        if "percentUsed" in line or '"subscription"' in line:
            idx = line.find("{")
            if idx >= 0:
                try:
                    payload = json.loads(line[idx:])
                    break
                except Exception:
                    pass
    if not isinstance(payload, dict):
        raise RuntimeError("PARSE_FAIL")
    # New shape wraps {success, subscription}; old shape was flat / subscription root.
    if isinstance(payload.get("subscription"), dict):
        sub = payload["subscription"]
    else:
        sub = payload.get("subscription") or payload
    usage = sub.get("usage") if isinstance(sub, dict) else {}
    if not isinstance(usage, dict):
        usage = {}
    percent_used = int(usage.get("percentUsed"))
    resets_at = usage.get("resetsAt")
    tier = sub.get("tier") if isinstance(sub, dict) else {}
    plan = "Muse"
    if isinstance(tier, dict):
        plan = tier.get("name") or tier.get("displayName") or plan
    reset_text = "重置时间未知"
    period_end = None
    if resets_at:
        period_end = str(int(resets_at))
        reset_text = (
            datetime.fromtimestamp(int(resets_at), tz=timezone.utc)
            .astimezone()
            .strftime("%m-%d %H:%M 重置")
        )
    remaining = max(0, min(100, 100 - percent_used))
    return {
        "percent_used": percent_used,
        "remaining": remaining,
        "plan": plan,
        "reset_text": reset_text,
        "period_end": period_end,
        "usage_label": sub.get("usageRowValueLabel") if isinstance(sub, dict) else None,
    }


def previous_windows(prev: dict) -> list:
    windows = prev.get("windows")
    return windows if isinstance(windows, list) else []


def detect_period_change(prev: dict, parsed: dict) -> bool:
    windows = previous_windows(prev)
    if not windows:
        return False
    old = windows[0] if isinstance(windows[0], dict) else {}
    old_rem = old.get("remainingPercent")
    old_reset = old.get("resetText")
    old_end = prev.get("periodEnd") or old.get("periodEnd")
    new_end = parsed.get("period_end")
    if new_end and old_end and str(new_end) != str(old_end):
        return True
    if parsed.get("reset_text") and isinstance(old_reset, str) and old_reset:
        if parsed["reset_text"] != old_reset:
            return True
    if isinstance(old_rem, (int, float)) and (
        parsed["remaining"] - float(old_rem)
    ) >= REMAINING_JUMP_THRESHOLD:
        return True
    return False


def write_snapshot(ok: bool, parsed: dict | None, err: str | None, period_changed: bool = False) -> None:
    now = datetime.now().astimezone()
    now_s = now.isoformat(timespec="seconds")
    if ok and parsed:
        status = (
            f"新周期已同步 {now.strftime('%H:%M')}"
            if period_changed
            else f"已同步 {now.strftime('%H:%M')}"
        )
        out = {
            "title": "Muse",
            "badge": str(parsed["plan"]),
            "status": status,
            "updatedAt": now_s,
            "lastSuccessAt": now_s,
            "lastAttemptAt": now_s,
            "syncStatus": "success",
            "lastError": None,
            "periodEnd": parsed.get("period_end"),
            "windows": [
                {
                    "label": "周额度",
                    "remainingPercent": parsed["remaining"],
                    "resetText": parsed["reset_text"],
                    "periodEnd": parsed.get("period_end"),
                }
            ],
        }
    else:
        prev = {}
        if OUT.exists():
            try:
                prev = json.loads(OUT.read_text(encoding="utf-8"))
            except Exception:
                prev = {}
        out = {
            "title": prev.get("title") or "Muse",
            "badge": prev.get("badge") or "Muse",
            "status": f"同步失败 {now.strftime('%H:%M')}",
            "updatedAt": prev.get("updatedAt") or prev.get("lastSuccessAt") or now_s,
            "lastSuccessAt": prev.get("lastSuccessAt"),
            "lastAttemptAt": now_s,
            "syncStatus": "error",
            "lastError": (err or "unknown")[:200],
            "periodEnd": prev.get("periodEnd"),
            "windows": prev.get("windows")
            or [{"label": "周额度", "remainingPercent": 0, "resetText": "—"}],
        }
    OUT.parent.mkdir(parents=True, exist_ok=True)
    tmp = OUT.with_suffix(".tmp")
    tmp.write_text(json.dumps(out, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(OUT)


def sync_once() -> int:
    """One poll cycle. Never stops the loop on NEED_LOGIN / stale action / auth."""
    if not CRED.exists():
        write_snapshot(False, None, "missing credentials")
        print("NO_CRED")
        return 2
    try:
        cookie = load_cookie()
    except Exception as e:
        write_snapshot(False, None, f"cookie read failed: {e}")
        print("COOKIE_FAIL")
        return 2

    candidates: list[str] = []
    cached = load_action()
    if cached:
        candidates.append(cached)
    if KNOWN_ACTION not in candidates:
        candidates.append(KNOWN_ACTION)

    last_err = None
    stale_hit = False
    for action in candidates:
        status, text = post_action(cookie, action)
        if status == 200 and "percentUsed" in text:
            parsed = parse_subscription(text)
            save_action(action)
            prev = {}
            if OUT.exists():
                try:
                    prev = json.loads(OUT.read_text(encoding="utf-8"))
                except Exception:
                    prev = {}
            period_changed = detect_period_change(prev, parsed)
            write_snapshot(True, parsed, None, period_changed)
            print(
                f"OK remaining={parsed['remaining']} used={parsed['percent_used']} "
                f"plan={parsed['plan']} reset={parsed['reset_text']}"
                + (" period=new" if period_changed else "")
            )
            return 0
        if status == 404 or "Server action not found" in text:
            last_err = f"stale action {action[:12]}"
            stale_hit = True
            continue
        if "auth.muse.ai" in text or status in (401, 403):
            # Keep retrying — user may refresh cookie; do not stop the loop.
            write_snapshot(False, None, "NEED_LOGIN")
            print("NEED_LOGIN")
            return 3
        last_err = f"status={status}"

    if stale_hit:
        clear_action()

    # rediscover every cycle until success after stale/404
    try:
        new_id = discover_action(cookie)
    except RuntimeError as e:
        if str(e) == "NEED_LOGIN":
            write_snapshot(False, None, "NEED_LOGIN")
            print("NEED_LOGIN")
            return 3
        write_snapshot(False, None, str(e))
        print("DISCOVER_FAIL", e)
        return 4
    except Exception as e:
        write_snapshot(False, None, str(e))
        print("DISCOVER_FAIL", e)
        return 4
    if not new_id:
        clear_action()
        write_snapshot(False, None, last_err or "NO_ACTION")
        print("NO_ACTION")
        return 5
    status, text = post_action(cookie, new_id)
    if status == 200 and "percentUsed" in text:
        parsed = parse_subscription(text)
        save_action(new_id)
        prev = {}
        if OUT.exists():
            try:
                prev = json.loads(OUT.read_text(encoding="utf-8"))
            except Exception:
                prev = {}
        period_changed = detect_period_change(prev, parsed)
        write_snapshot(True, parsed, None, period_changed)
        print(
            f"OK remaining={parsed['remaining']} used={parsed['percent_used']} "
            f"plan={parsed['plan']} reset={parsed['reset_text']} action=rediscovered"
            + (" period=new" if period_changed else "")
        )
        return 0
    if status == 404 or "Server action not found" in text:
        clear_action()
    write_snapshot(False, None, f"rediscover failed status={status}")
    print("FAIL", status)
    return 6


def pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        handle = ctypes.windll.kernel32.OpenProcess(0x1000, False, pid)
        if handle:
            ctypes.windll.kernel32.CloseHandle(handle)
            return True
        if ctypes.windll.kernel32.GetLastError() == 5:
            return True
        return False
    except Exception:
        return False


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
        handle.close()
        clear_stale_lock()
        try:
            handle = LOCK.open("a+", encoding="utf-8")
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
            return None


def next_backoff(fail_streak: int) -> int:
    idx = min(max(fail_streak - 1, 0), len(BACKOFF_STEPS) - 1)
    return BACKOFF_STEPS[idx]


def main() -> int:
    ap = argparse.ArgumentParser(description="Sync Muse.ai quota for QuotaDock")
    ap.add_argument("--loop", action="store_true", help="poll forever (never exit on errors)")
    ap.add_argument(
        "--interval",
        type=int,
        default=POLL_SEC,
        help=f"poll seconds (default {POLL_SEC}; env QUOTADOCK_MUSE_POLL_SEC)",
    )
    ap.add_argument("--once", action="store_true", help="alias for single sync (default)")
    args = ap.parse_args()
    if not args.loop:
        return sync_once()

    lock = acquire_lock()
    if lock is None:
        print("LOCK_HELD")
        return 0
    fail_streak = 0
    interval = max(30, args.interval)
    try:
        while True:
            try:
                rc = sync_once()
            except Exception as e:
                try:
                    write_snapshot(False, None, str(e))
                except Exception:
                    pass
                print("ERR", e)
                rc = 99
            if rc == 0:
                fail_streak = 0
                sleep_for = interval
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


if __name__ == "__main__":
    sys.exit(main())