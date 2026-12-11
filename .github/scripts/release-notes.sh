#!/usr/bin/env bash
# release-notes.sh <version>: print that version's section of CHANGELOG.md,
# without its heading. Fails when the changelog has no such section.
# Accepts both "## X.Y.Z (date)" and release-please's "## [X.Y.Z](link) (date)".
set -euo pipefail
version=${1:?usage: release-notes.sh <version>}
notes=$(awk -v plain="## $version" -v linked="## [$version]" '
  function heads(line, want) {
    return index(line, want) == 1 && (length(line) == length(want) || substr(line, length(want) + 1, 1) ~ /[ (]/)
  }
  heads($0, plain) || heads($0, linked) { found = 1; next }
  found && /^## / { exit }
  found { print }
' CHANGELOG.md)
if [[ -z ${notes//[[:space:]]/} ]]; then
  echo "CHANGELOG.md has no section for $version" >&2
  exit 1
fi
printf '%s\n' "$notes"
