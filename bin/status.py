#!/usr/bin/env python3
"""Print makemebetter's state as JSON for the bar widget (`makemebetter status`).

Cheap enough to run every minute: reads today's window log, counts today's shell
commands and Claude sessions, and parses the newest summary. Git commits are
counted at most every 10 minutes (cached in $XDG_RUNTIME_DIR).
"""
from __future__ import annotations

import collections
import datetime as dt
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

HOME = Path.home()
DATA = Path(os.environ["MAKEMEBETTER_DATA"])
CODE = Path(__file__).resolve().parent.parent
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or HOME / ".config") / "makemebetter/config.json"
INTERVAL = int(os.environ.get("MAKEMEBETTER_INTERVAL", "60"))
RUNTIME = Path(os.environ.get("XDG_RUNTIME_DIR") or "/tmp")
MAX_TEXT = 1200


def unit_state(unit: str) -> str:
    try:
        return subprocess.run(["systemctl", "--user", "is-active", unit], capture_output=True, text=True,
                              timeout=5).stdout.strip() or "unknown"
    except (OSError, subprocess.TimeoutExpired):
        return "unknown"


def unit_enabled(unit: str) -> bool:
    try:
        return subprocess.run(["systemctl", "--user", "is-enabled", "--quiet", unit], timeout=5).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def today_windows(day: dt.date) -> dict:
    f = DATA / "windows" / f"{day.isoformat()}.tsv"
    apps: collections.Counter = collections.Counter()
    first = last = None
    if f.exists():
        for line in f.read_text(errors="replace").splitlines():
            parts = line.split("\t", 2)
            if len(parts) < 2 or not parts[0].isdigit() or parts[1] in ("idle", "locked"):
                continue
            apps[parts[1]] += 1
            ts = int(parts[0])
            first = ts if first is None else first
            last = ts
    return {
        "activeMinutes": sum(apps.values()) * INTERVAL // 60,
        "firstActive": first,
        "lastActive": last,
        "topApps": [{"app": a[:60], "minutes": n * INTERVAL // 60} for a, n in apps.most_common(4)],
    }


def today_shell(start: float) -> int:
    hist = Path(os.environ.get("HISTFILE") or HOME / ".zsh_history")
    if not hist.exists():
        return 0
    n = 0
    with hist.open("rb") as fh:
        fh.seek(max(0, hist.stat().st_size - 400_000))  # today is near the end
        for line in fh.read().decode("utf-8", "replace").splitlines():
            m = re.match(r"^: (\d+):", line)
            if m and int(m.group(1)) >= start:
                n += 1
    return n


def today_claude(start: float) -> dict:
    sessions, projects = 0, set()
    for f in (HOME / ".claude/projects").glob("*/*.jsonl"):
        try:
            if f.stat().st_mtime >= start:
                sessions += 1
                projects.add(f.parent.name)
        except OSError:
            pass
    return {"sessions": sessions, "projects": len(projects)}


def today_commits(start: float) -> int:
    cache = RUNTIME / "makemebetter-commits.json"
    try:
        c = json.loads(cache.read_text())
        if c.get("day") == start and time.time() - c.get("at", 0) < 600:
            return int(c["count"])
    except (OSError, ValueError, KeyError):
        pass
    sys.path.insert(0, str(CODE / "bin"))
    from collect_day import DEV_ROOT, find_repos  # noqa: E402

    email = subprocess.run(["git", "config", "--global", "user.email"], capture_output=True, text=True).stdout.strip()
    seen: set[str] = set()
    for repo in find_repos(DEV_ROOT):
        cmd = ["git", "-C", str(repo), "log", "--all", "--no-merges", f"--since=@{int(start)}", "--pretty=%H"]
        if email:
            cmd.append(f"--author={email}")
        seen.update(subprocess.run(cmd, capture_output=True, text=True).stdout.split())
    try:
        cache.write_text(json.dumps({"day": start, "at": time.time(), "count": len(seen)}))
    except OSError:
        pass
    return len(seen)


def section(md: str, title: str) -> str:
    m = re.search(rf"^##\s+{re.escape(title)}[^\n]*\n(.*?)(?=^##\s|\Z)", md, re.S | re.M)
    return m.group(1).strip() if m else ""


def plain(md: str) -> str:
    text = re.sub(r"[*_`#>]", "", md)
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text)
    return " ".join(text.split())[:MAX_TEXT]


IDEAS_RE = re.compile(r"<!--\s*makemebetter:ideas\s*(\[.*?\])\s*-->", re.S)


def ideas(md: str) -> list[str]:
    """Improvement ideas: the summarizer's machine-readable block, else a best-effort parse."""
    m = IDEAS_RE.search(md)
    if m:
        try:
            items = json.loads(m.group(1))
            if isinstance(items, list):
                return [plain(str(i))[:90] for i in items[:30] if str(i).strip()]
        except ValueError:
            pass
    rep = section(md, "Repetition")
    found = re.findall(r"^\d+\.\s+\*\*([^*]+)\*\*", rep, re.M) or re.findall(r"^\d+\.\s+(.{0,90})", rep, re.M)
    return [plain(c)[:90] for c in found]


def summary_info(f: Path) -> dict:
    md = f.read_text(errors="replace")
    found = ideas(md)
    day = f.stem
    return {
        "day": day,
        "path": str(f),
        "brief": plain(section(md, "The day in brief")),
        "candidates": found[:8],
        "candidateCount": len(found),
        "reviewed": (DATA / "reviews" / f"{day}.md").exists(),
    }


def summaries() -> tuple[dict | None, dict | None, int]:
    """(newest full summary, today's partial summary, number of unreviewed full summaries)."""
    files = sorted(p for p in (DATA / "summaries").glob("*.md") if re.fullmatch(r"\d{4}-\d{2}-\d{2}\.md", p.name))
    latest = partial = None
    unreviewed = 0
    for f in reversed(files):
        is_partial = "makemebetter:partial" in f.read_text(errors="replace")[:200]
        if is_partial:
            if partial is None and f.stem == dt.date.today().isoformat():
                partial = {"day": f.stem, "path": str(f),
                           "at": dt.datetime.fromtimestamp(f.stat().st_mtime).strftime("%H:%M")}
            continue
        if latest is None:
            latest = summary_info(f)
        if not (DATA / "reviews" / f"{f.stem}.md").exists():
            unreviewed += 1
    return latest, partial, unreviewed


def backlog_open() -> int:
    f = DATA / "backlog.md"
    if not f.exists():
        return 0
    return len(re.findall(r"^\s*[-*]\s+\S", section(f.read_text(errors="replace"), "Open"), re.M))


def remote_info() -> dict | None:
    try:
        remote = json.loads(CONFIG.read_text()).get("remote")
    except (OSError, ValueError):
        remote = None
    if not remote:
        return None
    try:
        last = int((DATA / ".last-sync").read_text().strip())
    except (OSError, ValueError):
        last = None
    return {"path": remote, "reachable": (Path(remote) / "makemebetter.repo").exists(), "lastSync": last}


def main() -> None:
    today = dt.date.today()
    start = dt.datetime.combine(today, dt.time.min).astimezone().timestamp()
    summarizing = unit_state("makemebetter-summary.service") == "activating" \
        or unit_state("makemebetter-manual.service") in ("active", "activating")
    latest, partial, unreviewed = summaries()
    status = {
        "version": json.loads((CODE / "manifest.json").read_text()).get("version", "?"),
        "code": str(CODE),
        "data": str(DATA),
        "installed": unit_enabled("makemebetter-window.service") and unit_enabled("makemebetter-summary.timer"),
        "tracker": unit_state("makemebetter-window.service"),
        "summarizing": summarizing,
        "today": {
            **today_windows(today),
            "shellCommands": today_shell(start),
            "claude": today_claude(start),
            "commits": today_commits(start),
        },
        "latest": latest,
        "partial": partial,
        "unreviewedCount": unreviewed,
        "backlogOpen": backlog_open(),
        "remote": remote_info(),
        "folderPicker": shutil.which("zenity") is not None,
    }
    json.dump(status, sys.stdout)
    print()


if __name__ == "__main__":
    main()
