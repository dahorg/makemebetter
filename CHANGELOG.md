# Changelog

Versions follow [Semantic Versioning](https://semver.org). The version is set
in `manifest.json` only; the helper and the bar widget read it from there.

To release: bump `version` in `manifest.json` and add its section here in the
same pull request. After it is merged, tag the merge commit `vX.Y.Z` and push
the tag. The Release workflow checks the tag against the manifest and
publishes a GitHub release with that section as notes.

## 0.2.0 (2026-12-10)

### Added

- Choose the folder to copy your data to from the card: **Copy to a folder…**
  (or **Change folder…**) opens a folder chooser (zenity), and **Stop copying**
  turns the copy off and keeps what is already there. Picking a disk, or any
  folder with other files in it, puts the copy in a `makemebetter` folder
  inside it (`makemebetter pick-remote`).

## 0.1.0 (2026-12-10)

First release.

### Added

- Records your day locally: the focused window every minute (Hyprland), Claude
  Code prompts, zsh history and your own git commits under `~/dev`. Time away
  from the keyboard (3 minutes without input) and a locked screen count as idle.
- A redacted digest of the day, and a summary written with `claude -p` shortly
  after midnight: the day in brief, what got done, time and focus, repeated
  work worth a skill or a script, friction, and suggestions for tomorrow.
- "Summarize today" for a summary of the day so far, replaced at midnight.
- `/review-day`: a Claude Code skill that goes through a summary's ideas one at
  a time, builds the ones you accept, and keeps a backlog of the rest.
- A bar widget: today's screen time, Claude sessions, shell commands and
  commits, the latest summary and its ideas, and buttons to review, open or
  summarize. A dot marks summaries you have not reviewed.
- Data lives in `~/.local/share/makemebetter`, never in the plugin folder, and
  is copied to a folder you choose (such as an external drive) when it is
  connected.
- Secrets, tokens, emails and long IDs are redacted before anything is
  summarized.
