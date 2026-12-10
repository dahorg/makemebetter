# makemebetter: a daily review of your work, from the Omarchy bar

An Omarchy shell plugin (`io.github.dahorg.makemebetter`) that records what you
do during the day, has Claude write a summary of it at midnight, and opens a
review that turns the work you keep repeating into skills, slash commands,
scripts and habits.

It reads four things: which window has focus (sampled once a minute), your
prompts to Claude Code, your zsh history and your git commits. Everything stays
on your machine. Claude sees only a redacted digest, with tools and connectors
switched off.

Requires Omarchy 4.5 or newer and Claude Code.

## Dependencies

| Package | Needed for | Install |
|---|---|---|
| `claude` (Claude Code) | writing summaries, the review | [claude.com/claude-code](https://claude.com/claude-code) |
| `python3` | building the digest | ships with Omarchy |
| `jq`, `rsync` | the helper script, copying to a remote | ship with Omarchy |
| `hyprctl` | recording the focused window | ships with Omarchy |
| `systemd` (user instance) | the recorder and the midnight timer | ships with Omarchy |
| `zenity` (optional) | the folder chooser for the external copy | `omarchy pkg add zenity` |

## Install

```bash
omarchy plugin add https://github.com/dahorg/makemebetter --enable
```

Or from a checkout you work on:

```bash
git clone https://github.com/dahorg/makemebetter ~/dev/makemebetter
ln -s ~/dev/makemebetter ~/.config/omarchy/plugins/io.github.dahorg.makemebetter
omarchy bar put io.github.dahorg.makemebetter --section right
```

The shell doesn't watch files behind a symlink, and a plugin reload can keep
the old QML, so after changing a checkout run `omarchy restart shell`.

## First-time setup

Click the icon (a head with a lightbulb). Until recording is set up, the icon has a
red dot and the card shows **Start recording**. Clicking it installs and starts two
systemd user units:

* `makemebetter-window.service` records the focused window once a minute;
* `makemebetter-summary.timer` writes the summary at 00:00. It also runs hourly to
  catch up on days missed while the laptop was asleep or off, up to 7 days back.

Optionally, copy your data to an external disk as well: click **Copy to a
folder…** at the bottom of the card and pick the disk. Picking a disk, or any
folder with other files in it, puts the copy in a `makemebetter` folder inside
it; an empty folder or an earlier copy is used as it is. Or from the command line:

```bash
bin/makemebetter remote /run/media/$USER/SSD/makemebetter
```

## Usage

| Where | What |
|---|---|
| Bar icon | Left-click opens the card; middle-click starts a review of the latest summary. A dot means a summary is waiting to be reviewed (red: setup unfinished). The icon turns urgent if the recorder has stopped. |
| Card → Today | Time at the screen, Claude sessions, shell commands, commits, and the apps you spent the most time in. |
| Card → Summary | The latest summary's "day in brief" and its improvement ideas, with **Review with Claude**, **Open summary** and **Summarize today** (a summary of today so far; the midnight run replaces it). |
| Card → footer | Whether the remote copy is up to date and how many ideas are in the backlog, with **Copy now**, **Change folder…** (choose where the copy goes) and **Stop copying** (the copy already there is kept). |

**Review with Claude** opens a terminal running Claude in this folder with
`/review-day`. It starts with a short recap, then goes through the ideas one at a
time, each with the evidence and a recommendation. For each one you choose
**build now**, **add to backlog** or **reject**. Building a skill goes through Claude's
skill-creator. Hooks and settings changes are written out for you to apply. Every
decision goes into `reviews/<day>.md` and `backlog.md`, so an idea that keeps
coming back gains weight and a rejected one isn't proposed again.

### Command line

Everything the card does goes through `bin/makemebetter`:

```bash
bin/makemebetter help
bin/makemebetter info              # what the card shows, as text
bin/makemebetter status | jq       # the same, as JSON
bin/makemebetter summarize 2026-12-09
bin/makemebetter review            # Claude with /review-day, in this terminal
bin/makemebetter collect           # today's redacted digest, without Claude
bin/makemebetter remote <folder>   # copy data to <folder>; --unset to stop
bin/makemebetter pick-remote       # the same, with a folder chooser
```

## Your data

Data lives in `~/.local/share/makemebetter`, never in the plugin folder. The plugin
may be published, and the shell reloads a plugin whenever a file in its folder
changes.

```
~/.local/share/makemebetter/
  windows/      focused-window samples, one TSV per day
  digests/      redacted daily digests: what Claude is given
  summaries/    daily summaries
  reviews/      what you decided in each review
  backlog.md    improvement ideas: open, done, rejected
```

Settings are in `~/.config/makemebetter/config.json`: `remote` (a folder to copy to)
and, optionally, `data` (to keep the data somewhere else). A remote copy only adds
and updates files and never deletes anything. A remote on a disk that isn't plugged
in is skipped and copied to the next time it's there.

**What is redacted.** Before anything is written to a digest: tokens and API keys
(GitHub, Slack, AWS, `sk-…`), JWTs, private keys, `password=`/`secret=`-style
values, credentials in URLs, bearer tokens, long opaque strings, GUIDs, email
addresses and 11-digit national ID numbers. Text you pasted into Claude (logs,
configs) is replaced by `[pasted N chars]`; only the words you typed are kept.
This works by pattern matching and is not a guarantee, so treat the data folder
(and the remote) as sensitive. A FAT-formatted disk has no file permissions.

## How it works

* `bin/window-tracker.sh` appends `epoch, window class, title` to
  `windows/<day>.tsv`. It writes `locked` while hyprlock runs, and `idle` when nothing
  has focus or the bar widget's idle monitor has seen no keyboard or mouse input for
  3 minutes. Idle inhibitors, such as a playing video, count as active.
* `bin/collect_day.py` builds the day's digest: screen time per app and window,
  Claude prompts per project (with branches, tools and skills used), the shell
  timeline with repeated commands, and commits across `~/dev`. Worktrees of one
  repo are counted once.
* `bin/summarize-day.sh` skips days with no activity at all. Only one summary runs
  at a time. After a failure, the hourly timer retries after 1, 2, 4… hours, and you're
  notified once per day, not every hour. A **Summarize today** summary is marked
  partial: the card lists it separately, and the midnight run replaces it with the
  full day.
* It gives the digest to
  `claude -p --tools "" --strict-mcp-config --no-session-persistence` with
  `prompts/summarize.md` and saves the summary. The prompt asks for a
  machine-readable list of ideas at the end, which is what the card shows. The model is `sonnet` unless
  `MAKEMEBETTER_MODEL` is set.
* `bin/status.py` is what the card polls: every 5 minutes, or every 5 seconds while
  the card is open. Git commits are counted at most every 10 minutes.
* Logs go to the journal:
  `journalctl --user -u makemebetter-window -u makemebetter-summary -u makemebetter-manual`.

## Removal

```bash
bin/makemebetter uninstall                       # stop and remove the systemd units
omarchy plugin remove io.github.dahorg.makemebetter
```

Your data in `~/.local/share/makemebetter`, the remote copy and
`~/.config/makemebetter/` are left alone; delete them yourself if you want them gone.

## License

MIT
