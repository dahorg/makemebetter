#!/usr/bin/env python3
"""Collect one day's activity into a redacted markdown digest.

Sources: Claude Code transcripts, zsh history, git commits under ~/dev,
and the window-tracker log. Output goes to the local data folder; secrets and obvious
personal identifiers are redacted before anything is written.

Usage: collect_day.py [YYYY-MM-DD]   (default: today)
"""
from __future__ import annotations

import collections
import datetime as dt
import json
import os
import re
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
# Data folder; bin/makemebetter sets MAKEMEBETTER_DATA from the config.
DATA = Path(os.environ.get("MAKEMEBETTER_DATA") or Path(os.environ.get("XDG_DATA_HOME") or HOME / ".local/share") / "makemebetter")
CLAUDE_PROJECTS = HOME / ".claude/projects"
ZSH_HISTORY = Path(os.environ.get("HISTFILE", HOME / ".zsh_history"))
DEV_ROOT = Path(os.environ.get("MAKEMEBETTER_DEV_ROOT", HOME / "dev"))

MAX_PROMPT_CHARS = 600
MAX_PROMPTS_PER_PROJECT = 80
MAX_SHELL_LINES = 600

# --- redaction -------------------------------------------------------------

REDACTIONS: list[tuple[re.Pattern, str]] = [
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----", re.S), "[PRIVATE-KEY]"),
    (re.compile(r"\beyJ[\w-]{10,}\.[\w-]{10,}\.[\w-]{10,}"), "[JWT]"),
    (re.compile(r"\b(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})"), "[GITHUB-TOKEN]"),
    (re.compile(r"\bsk-[A-Za-z0-9_-]{20,}"), "[API-KEY]"),
    (re.compile(r"\bAKIA[0-9A-Z]{16}\b"), "[AWS-KEY]"),
    (re.compile(r"\bxox[abposr]-[A-Za-z0-9-]{10,}"), "[SLACK-TOKEN]"),
    (re.compile(r"(?i)(AccountKey|SharedAccessKey|sig|password|pwd|secret|token|api[_-]?key|client[_-]?secret)\s*[=:]\s*[^\s;&'\"]+"), r"\1=[REDACTED]"),
    (re.compile(r"(?i)(--(?:password|secret|token|client-secret|api-key)[= ])\S+"), r"\1[REDACTED]"),
    (re.compile(r"(?i)(authorization:\s*(?:bearer|basic)\s+)\S+"), r"\1[REDACTED]"),
    (re.compile(r"(?i)\b(bearer)\s+[A-Za-z0-9._~+/-]{20,}=*"), r"\1 [REDACTED]"),
    (re.compile(r"://[^/\s:@]+:[^/\s@]+@"), "://[CREDENTIALS]@"),
    (re.compile(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"), "[GUID]"),
    (re.compile(r"\b\d{6}\s?\d{5}\b"), "[11-DIGIT-ID]"),  # Norwegian national ID numbers
    (re.compile(r"\b[\w.+-]+@[\w-]+\.[\w.-]+\b"), "[EMAIL]"),
    (re.compile(r"\b[A-Za-z0-9+/]{40,}={0,2}"), "[LONG-OPAQUE-STRING]"),
]


def redact(text: str) -> str:
    for pattern, repl in REDACTIONS:
        text = pattern.sub(repl, text)
    return text


def clip(text: str, n: int) -> str:
    text = " ".join(text.split())
    return text if len(text) <= n else text[: n - 1] + "…"


# --- helpers ---------------------------------------------------------------


def day_bounds(day: dt.date) -> tuple[float, float]:
    start = dt.datetime.combine(day, dt.time.min).astimezone()
    return start.timestamp(), (start + dt.timedelta(days=1)).timestamp()


def parse_iso(ts: str) -> float | None:
    try:
        return dt.datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp()
    except (ValueError, AttributeError):
        return None


def hhmm(epoch: float) -> str:
    return dt.datetime.fromtimestamp(epoch).strftime("%H:%M")


def short_project(path: str) -> str:
    p = path.replace(str(HOME), "~")
    return p.removeprefix("~/dev/") if p.startswith("~/dev/") else p


# --- Claude Code -----------------------------------------------------------

NOISE_PREFIXES = ("<command-", "<local-command", "<system-reminder", "Caveat:", "[Request interrupted",
                  "This session is being continued", "<task-notification")
PASTE_RE = re.compile(r"<pasted_content[^>]*>(.*?)</pasted_content[^>]*>", re.S)
TAG_BLOCK_RE = re.compile(r"<(system-reminder|ide_[a-z_]+)>.*?</\1>", re.S)


def clean_prompt(text: str) -> str:
    """Keep the user's own words; replace pasted material (logs, configs) with a size marker."""
    text = PASTE_RE.sub(lambda m: f"[pasted {len(m.group(1))} chars]", text)
    return TAG_BLOCK_RE.sub("", text).strip()


def collect_claude(start: float, end: float) -> str:
    sessions: dict[str, dict] = {}
    if not CLAUDE_PROJECTS.is_dir():
        return "_No Claude Code transcripts found._\n"

    for f in CLAUDE_PROJECTS.glob("*/*.jsonl"):
        try:
            if f.stat().st_mtime < start:
                continue
            lines = f.read_text(errors="replace").splitlines()
        except OSError:
            continue
        for raw in lines:
            try:
                ev = json.loads(raw)
            except json.JSONDecodeError:
                continue
            ts = parse_iso(ev.get("timestamp", ""))
            if ts is None or not (start <= ts < end):
                continue
            sid = ev.get("sessionId") or f.stem
            s = sessions.setdefault(sid, {
                "cwd": ev.get("cwd") or f.parent.name, "branch": ev.get("gitBranch"),
                "first": ts, "last": ts, "prompts": [], "tools": collections.Counter(),
                "skills": collections.Counter(),
            })
            s["first"], s["last"] = min(s["first"], ts), max(s["last"], ts)
            msg = ev.get("message") or {}
            if ev.get("type") == "user" and not ev.get("isMeta"):
                content = msg.get("content")
                if isinstance(content, list):
                    content = " ".join(c.get("text", "") for c in content if isinstance(c, dict) and c.get("type") == "text")
                if isinstance(content, str) and content.strip():
                    text = clean_prompt(content)
                    m = re.search(r"<command-name>/?([^<]+)</command-name>", text)
                    if m:
                        s["prompts"].append((ts, f"/{m.group(1).strip()}"))
                    elif not text.startswith(NOISE_PREFIXES):
                        s["prompts"].append((ts, text))
            elif ev.get("type") == "assistant":
                for c in msg.get("content") or []:
                    if isinstance(c, dict) and c.get("type") == "tool_use":
                        name = c.get("name", "?")
                        s["tools"][name] += 1
                        if name == "Skill":
                            s["skills"][str((c.get("input") or {}).get("skill", "?"))] += 1

    sessions = {k: v for k, v in sessions.items() if v["prompts"] or v["tools"]}
    if not sessions:
        return "_No Claude Code activity._\n"

    by_project: dict[str, list[dict]] = collections.defaultdict(list)
    for s in sessions.values():
        by_project[short_project(s["cwd"])].append(s)

    out = [f"{len(sessions)} sessions across {len(by_project)} projects.\n"]
    for project, ss in sorted(by_project.items(), key=lambda kv: min(s["first"] for s in kv[1])):
        tools = sum((s["tools"] for s in ss), collections.Counter())
        skills = sum((s["skills"] for s in ss), collections.Counter())
        branches = sorted({s["branch"] for s in ss if s["branch"] and s["branch"] != "HEAD"})
        span = f"{hhmm(min(s['first'] for s in ss))}–{hhmm(max(s['last'] for s in ss))}"
        out.append(f"\n### {project}  ({len(ss)} sessions, {span})")
        if branches:
            out.append(f"Branches: {', '.join(branches)}")
        if tools:
            out.append("Tools: " + ", ".join(f"{k}×{v}" for k, v in tools.most_common(12)))
        if skills:
            out.append("Skills used: " + ", ".join(f"{k}×{v}" for k, v in skills.most_common()))
        prompts = sorted(p for s in ss for p in s["prompts"])
        if len(prompts) > MAX_PROMPTS_PER_PROJECT:
            out.append(f"({len(prompts) - MAX_PROMPTS_PER_PROJECT} earlier prompts omitted)")
            prompts = prompts[-MAX_PROMPTS_PER_PROJECT:]
        for ts, text in prompts:
            out.append(f"- {hhmm(ts)} {clip(redact(text), MAX_PROMPT_CHARS)}")
    return "\n".join(out) + "\n"


# --- shell -----------------------------------------------------------------

HIST_RE = re.compile(r"^: (\d+):\d+;(.*)$")


def read_zsh_history(path: Path) -> str:
    """zsh stores some bytes "metafied": 0x83 followed by the byte XOR 0x20."""
    raw, out, i = path.read_bytes(), bytearray(), 0
    while i < len(raw):
        if raw[i] == 0x83 and i + 1 < len(raw):
            out.append(raw[i + 1] ^ 0x20)
            i += 2
        else:
            out.append(raw[i])
            i += 1
    return out.decode("utf-8", "replace")


def collect_shell(start: float, end: float) -> str:
    if not ZSH_HISTORY.exists():
        return "_No zsh history found._\n"
    entries: list[tuple[int, str]] = []
    current: list | None = None
    for line in read_zsh_history(ZSH_HISTORY).splitlines():
        m = HIST_RE.match(line)
        if m:
            current = [int(m.group(1)), m.group(2)]
            entries.append(current)  # type: ignore[arg-type]
        elif current is not None:  # multi-line command continuation
            current[1] += "\n" + line
    day = [(ts, cmd.strip()) for ts, cmd in entries if start <= ts < end and cmd.strip()]
    if not day:
        return "_No shell commands (or history has no timestamps)._\n"

    base = collections.Counter(cmd.split()[0] for _, cmd in day if cmd.split())
    out = [f"{len(day)} commands. Most used programs: " + ", ".join(f"{k}×{v}" for k, v in base.most_common(15)), ""]
    repeated = collections.Counter(cmd for _, cmd in day)
    reps = [(c, n) for c, n in repeated.most_common(20) if n >= 3]
    if reps:
        out.append("Repeated exact commands:")
        out += [f"- ×{n} `{clip(redact(c), 200)}`" for c, n in reps]
        out.append("")
    out.append("Timeline (consecutive duplicates collapsed):")
    shown, prev = 0, None
    for ts, cmd in day:
        if cmd == prev:
            continue
        prev = cmd
        out.append(f"- {hhmm(ts)} `{clip(redact(cmd), 240)}`")
        shown += 1
        if shown >= MAX_SHELL_LINES:
            out.append(f"- … ({len(day) - shown} more)")
            break
    return "\n".join(out) + "\n"


# --- git -------------------------------------------------------------------


def find_repos(root: Path, depth: int = 3) -> list[Path]:
    repos = []
    for dirpath, dirnames, _ in os.walk(root):
        rel = Path(dirpath).relative_to(root)
        if (Path(dirpath) / ".git").exists():
            repos.append(Path(dirpath))
            dirnames[:] = []
            continue
        if len(rel.parts) >= depth:
            dirnames[:] = []
        dirnames[:] = [d for d in dirnames if not d.startswith(".") and d not in ("node_modules", "vendor")]
    return repos


def collect_git(start: float, end: float) -> str:
    if not DEV_ROOT.is_dir():
        return "_No ~/dev directory._\n"
    try:
        email = subprocess.run(["git", "config", "--global", "user.email"], capture_output=True, text=True).stdout.strip()
    except OSError:
        return "_git not available._\n"
    since, until = dt.datetime.fromtimestamp(start).isoformat(), dt.datetime.fromtimestamp(end).isoformat()
    out, seen = [], set()
    for repo in sorted(find_repos(DEV_ROOT)):
        cmd = ["git", "-C", str(repo), "log", "--all", "--no-merges", f"--since={since}", f"--until={until}",
               "--date=format:%H:%M", "--pretty=format:%H\t%ad\t%D\t%s", "--shortstat"]
        if email:
            cmd.append(f"--author={email}")
        res = subprocess.run(cmd, capture_output=True, text=True)
        if res.returncode or not res.stdout.strip():
            continue
        entries, keep = [], False
        for line in res.stdout.splitlines():
            if "\t" in line:
                sha, t, refs, subj = line.split("\t", 3)
                keep = sha not in seen  # worktrees of one repo share commits
                seen.add(sha)
                if keep:
                    entries.append(f"- {t} {clip(redact(subj), 160)}" + (f"  [{refs}]" if refs else ""))
            elif "changed" in line and keep and entries:
                entries[-1] += f"  ({line.strip()})"
        if not entries:
            continue
        out.append(f"\n### {short_project(str(repo))} ({len(entries)} commits)")
        out += entries
    return ("\n".join(out) + "\n") if out else "_No commits._\n"


# --- windows ---------------------------------------------------------------


def collect_windows(day: dt.date) -> str:
    f = DATA / "windows" / f"{day.isoformat()}.tsv"
    if not f.exists():
        return "_No window-tracker data (is makemebetter-window.service running?)._\n"
    rows = []
    for line in f.read_text(errors="replace").splitlines():
        parts = line.split("\t", 2)
        if len(parts) == 3 and parts[0].isdigit():
            rows.append((int(parts[0]), parts[1], parts[2]))
    if not rows:
        return "_Window log empty._\n"
    interval = int(os.environ.get("MAKEMEBETTER_INTERVAL", "60"))
    by_class, by_title = collections.Counter(), collections.Counter()
    hours: dict[int, collections.Counter] = collections.defaultdict(collections.Counter)
    for ts, cls, title in rows:
        by_class[cls] += 1
        if cls not in ("idle", "locked"):
            by_title[(cls, clip(redact(title), 90))] += 1
            hours[dt.datetime.fromtimestamp(ts).hour][cls] += 1
    active = sum(n for c, n in by_class.items() if c not in ("idle", "locked"))
    if active == 0:
        return "_No focused-window activity (only idle or locked)._\n"
    first = next((ts for ts, c, _ in rows if c not in ("idle", "locked")), rows[0][0])
    last = next((ts for ts, c, _ in reversed(rows) if c not in ("idle", "locked")), rows[-1][0])

    def mins(n: int) -> str:
        m = n * interval // 60
        return f"{m // 60}h{m % 60:02d}m" if m >= 60 else f"{m}m"

    out = [f"Active at the screen ≈ {mins(active)} (first {hhmm(first)}, last {hhmm(last)}); "
           f"locked {mins(by_class['locked'])}, idle {mins(by_class['idle'])}.", "", "Time per app:"]
    out += [f"- {c}: {mins(n)}" for c, n in by_class.most_common() if c not in ("idle", "locked") and n * interval >= 120]
    out += ["", "Top windows:"]
    out += [f"- {mins(n)} {c} — {t}" for (c, t), n in by_title.most_common(25) if n * interval >= 180]
    out += ["", "Dominant app per hour:"]
    out += [f"- {h:02d}:00 {hours[h].most_common(1)[0][0]}" for h in sorted(hours)]
    return "\n".join(out) + "\n"


# --- main ------------------------------------------------------------------


NO_ACTIVITY_EXIT = 3


def build_digest(day: dt.date) -> tuple[str, bool]:
    """The digest, and whether any source had activity (empty sources start with "_")."""
    start, end = day_bounds(day)
    sections = [
        ("Screen time (focused windows)", collect_windows(day)),
        ("Claude Code sessions (your prompts, per project)", collect_claude(start, end)),
        ("Shell commands", collect_shell(start, end)),
        ("Git commits", collect_git(start, end)),
    ]
    lines = [f"# Activity digest for {day.isoformat()} ({day.strftime('%A')})", ""]
    for title, body in sections:
        lines += [f"## {title}", body]
    return "\n".join(lines), any(not body.startswith("_") for _, body in sections)


def main() -> None:
    day = dt.date.fromisoformat(sys.argv[1]) if len(sys.argv) > 1 else dt.date.today()
    out_dir = DATA / "digests"
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / f"{day.isoformat()}.md"
    text, active = build_digest(day)
    path.write_text(text)
    print(path)
    if not active:
        sys.exit(NO_ACTIVITY_EXIT)  # digest written; tells the summarizer there's nothing to summarize


if __name__ == "__main__":
    main()
