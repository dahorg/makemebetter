#!/usr/bin/env bash
# Build the digest for a day and have headless Claude write the summary, then copy
# the data to the remote if one is configured and reachable.
#
#   summarize-day.sh            -> summarize every finished day in the last 7 days
#                                  that has no summary yet (run by the timer; catches
#                                  up on days the laptop was asleep or off)
#   summarize-day.sh 2026-12-09 -> (re)summarize that one day
#
# Days with no activity are skipped. After a failure the timer retries with backoff
# (1, 2, 4, 8… hours) and notifies only on the first failure of a day.
set -euo pipefail
# shellcheck source=bin/common.sh
source "$(dirname "$0")/common.sh"
MODEL="${MAKEMEBETTER_MODEL:-sonnet}"
STATE="$MMB_DATA/.state"
NO_ACTIVITY=3

notify() { command -v notify-send >/dev/null && notify-send -a makemebetter "$@" || true; }
mmb_init_data
mkdir -p "$STATE"

if ! CLAUDE="$(mmb_find_claude)"; then
  echo "Cannot find the claude CLI (not on PATH: $PATH, nor in the usual install folders)." >&2
  # Notify once, not on every hourly retry.
  if [[ ! -f "$STATE/no-claude" ]]; then
    notify -u critical "Daily summary failed" "The claude CLI was not found. Run: makemebetter install"
    touch "$STATE/no-claude"
  fi
  exit 1
fi
rm -f "$STATE/no-claude"

# One summarizer at a time (timer, "Summarize today" and the command line share the lock).
exec 9>"$STATE/summarize.lock"
if ! flock -n 9; then
  echo "A summary is already being written." >&2
  exit 0
fi

is_partial() { [[ -f "$1" ]] && grep -q 'makemebetter:partial' "$1"; }

# Failure bookkeeping: $STATE/failed-<day> holds "<count> <epoch of last attempt>".
failure_count() { local f="$STATE/failed-$1"; if [[ -f "$f" ]]; then cut -d' ' -f1 "$f"; else echo 0; fi; }
backoff_over() {
  local f="$STATE/failed-$1" count last wait
  [[ -f "$f" ]] || return 0
  read -r count last <"$f"
  wait=$(( 3600 * (1 << (count > 5 ? 5 : count - 1)) ))
  (( $(date +%s) - last >= wait - 300 ))
}

summarize() { # day, interactive(0|1)
  local day="$1" interactive="$2" digest summary tmp rc=0 count
  digest="$(python3 -I "$MMB_CODE/bin/collect_day.py" "$day")" || rc=$?
  if (( rc == NO_ACTIVITY )); then
    echo "No activity on $day; nothing to summarize."
    touch "$STATE/empty-$day"
    return 0
  elif (( rc != 0 )); then
    echo "Building the digest for $day failed." >&2
    rc=1
  fi

  summary="$MMB_DATA/summaries/$day.md"
  if (( rc == 0 )); then
    tmp="$(mktemp "$STATE/summary-$day.XXXX")"
    # No tools, no MCP servers, no saved session: the model only reads the digest on stdin.
    if "$CLAUDE" -p "$(cat "$MMB_CODE/prompts/summarize.md")" \
        --model "$MODEL" --tools "" --strict-mcp-config --no-session-persistence \
        <"$digest" >"$tmp" && [[ -s "$tmp" ]]; then
      {
        if [[ "$day" == "$(date +%F)" ]]; then
          # Same-day summary: marked partial so the midnight run replaces it.
          echo "<!-- makemebetter:partial -->"
          echo "# Daily summary — $day (so far, $(date +%H:%M))"
        else
          echo "# Daily summary — $day"
        fi
        echo; cat "$tmp"
      } >"$summary.new"
      mv "$summary.new" "$summary"
      rm -f "$tmp" "$STATE/failed-$day"
      echo "wrote $summary"
      notify "Daily summary ready ($day)" "Click the makemebetter icon in the bar to review it."
      return 0
    fi
    rm -f "$tmp"
  fi

  count=$(( $(failure_count "$day") + 1 ))
  echo "$count $(date +%s)" >"$STATE/failed-$day"
  echo "Summary for $day failed (attempt $count)." >&2
  if (( interactive || count == 1 )); then
    notify -u critical "Daily summary failed ($day)" \
      "It will be retried automatically. Details: journalctl --user -u makemebetter-summary -u makemebetter-manual"
  fi
  return 1
}

status=0
if [[ $# -ge 1 ]]; then
  summarize "$1" 1 || status=1
else
  for i in 7 6 5 4 3 2 1; do
    day="$(date -d "-$i day" +%F)"
    f="$MMB_DATA/summaries/$day.md"
    if [[ -f "$f" ]] && ! is_partial "$f"; then continue; fi
    [[ -f "$STATE/empty-$day" ]] && continue
    backoff_over "$day" || continue
    # Older days only when the recorder ran (skips days the laptop was off);
    # yesterday always gets a look, since Claude, shell or git may have activity.
    if [[ -f "$MMB_DATA/windows/$day.tsv" || $i -eq 1 ]]; then
      summarize "$day" 0 || status=1
    fi
  done
fi

mmb_sync || true
exit $status
