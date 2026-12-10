#!/usr/bin/env bash
# Samples the focused Hyprland window once a minute and appends it to a daily TSV:
#   <epoch>\t<class>\t<title>
# Writes "locked" while hyprlock runs, and "idle" when no window has focus or the bar
# widget's idle monitor has seen no keyboard or mouse input for 3 minutes.
set -u
# shellcheck source=bin/common.sh
source "$(dirname "$0")/common.sh"

INTERVAL="${MAKEMEBETTER_INTERVAL:-60}"
mmb_init_data

while true; do
  now=$(date +%s)
  if pgrep -x hyprlock >/dev/null 2>&1; then
    line=$(printf '%s\tlocked\t' "$now")
  elif [[ -e "$MMB_IDLE_FLAG" ]]; then
    line=$(printf '%s\tidle\t' "$now")
  else
    json=$(hyprctl activewindow -j 2>/dev/null || echo '{}')
    line=$(jq -r --arg t "$now" '
      if (.class // "") == "" then "\($t)\tidle\t"
      else "\($t)\t\(.class)\t\(.title // "" | gsub("[\t\n]"; " "))" end' <<<"$json" 2>/dev/null \
      || printf '%s\tidle\t' "$now")
  fi
  printf '%s\n' "$line" >>"$MMB_DATA/windows/$(date +%F).tsv"
  sleep "$INTERVAL"
done
