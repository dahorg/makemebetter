# shellcheck shell=bash
# Shared helpers: where things live.
#
#   code     this folder (the plugin / git checkout)
#   config   ~/.config/makemebetter/config.json   {"remote": "/path", "data": "/path"}
#   data     ~/.local/share/makemebetter (or config "data", or MAKEMEBETTER_DATA)
#
# Data never lives in the code folder: it may be published, and the Omarchy shell
# reloads a plugin whenever any file under its folder changes.

# Read by the scripts that source this file.
# shellcheck disable=SC2034
MMB_CODE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
MMB_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/makemebetter/config.json"
MMB_MARKER="makemebetter.repo"
# Present while the bar widget's idle monitor sees no input (see BarWidget.qml).
# shellcheck disable=SC2034
MMB_IDLE_FLAG="${XDG_RUNTIME_DIR:-/tmp}/makemebetter/idle"

mmb_config_get() {
  [[ -f "$MMB_CONFIG" ]] || return 0
  jq -r --arg k "$1" '.[$k] // empty' "$MMB_CONFIG" 2>/dev/null || true
}

mmb_config_set() { # key value ("" removes the key)
  local tmp
  mkdir -p "$(dirname "$MMB_CONFIG")"
  [[ -f "$MMB_CONFIG" ]] || echo '{}' >"$MMB_CONFIG"
  tmp="$(mktemp "$MMB_CONFIG.XXXX")"
  if [[ -z "$2" ]]; then
    jq --arg k "$1" 'del(.[$k])' "$MMB_CONFIG" >"$tmp"
  else
    jq --arg k "$1" --arg v "$2" '.[$k] = $v' "$MMB_CONFIG" >"$tmp"
  fi
  mv "$tmp" "$MMB_CONFIG"
}

MMB_DATA="${MAKEMEBETTER_DATA:-$(mmb_config_get data)}"
MMB_DATA="${MMB_DATA:-${XDG_DATA_HOME:-$HOME/.local/share}/makemebetter}"
export MAKEMEBETTER_DATA="$MMB_DATA"

# Create the data folder layout (idempotent).
mmb_init_data() {
  mkdir -p "$MMB_DATA"/{windows,digests,summaries,reviews}
  chmod 700 "$MMB_DATA"
  [[ -f "$MMB_DATA/$MMB_MARKER" ]] || printf 'format=1\ncreated=%s\n' "$(date -Iseconds)" >"$MMB_DATA/$MMB_MARKER"
  [[ -f "$MMB_DATA/backlog.md" ]] || cat >"$MMB_DATA/backlog.md" <<'EOF'
# Improvement backlog

Ideas from daily reviews: skills, automations, habits. The /review-day skill updates this.

## Open

## Done

## Rejected
EOF
}

mmb_remote() { mmb_config_get remote; }

# Copy data to the remote if it is reachable. Never deletes anything on the remote.
# Returns 0 when synced or when no remote is set, 2 when the remote is unreachable.
mmb_sync() {
  local remote
  remote="$(mmb_remote)"
  [[ -z "$remote" ]] && return 0
  if [[ ! -f "$remote/$MMB_MARKER" ]]; then
    echo "Remote $remote is not available (disk unplugged?); will sync later." >&2
    return 2
  fi
  # -rt instead of -a: the remote may be vfat/exFAT, which can't hold owners or modes.
  rsync -rt --modify-window=2 --exclude='.*' "$MMB_DATA"/ "$remote"/ &&
    date +%s >"$MMB_DATA/.last-sync"
}

# Print the path of the claude CLI. The systemd units get the PATH from install time,
# which goes stale when claude moves (e.g. a wrapper folder disappears, or it is
# reinstalled through mise), so fall back to the usual install locations.
mmb_find_claude() {
  local c
  c="$(command -v claude 2>/dev/null)" && { echo "$c"; return 0; }
  for c in "$HOME/.local/bin/claude" \
           "${XDG_DATA_HOME:-$HOME/.local/share}/mise/installs/claude/latest/claude" \
           "$HOME/.claude/local/claude"; do
    [[ -x "$c" ]] && { echo "$c"; return 0; }
  done
  if command -v mise >/dev/null 2>&1 && c="$(mise which claude 2>/dev/null)" && [[ -x "$c" ]]; then
    echo "$c"; return 0
  fi
  return 1
}
