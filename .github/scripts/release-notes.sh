#!/usr/bin/env bash
# release-notes.sh <version>: print that version's section of CHANGELOG.md,
# without its heading. Fails when the changelog has no such section.
set -euo pipefail
version=${1:?usage: release-notes.sh <version>}
notes=$(awk -v want="## $version" '
  index($0, want) == 1 && (length($0) == length(want) || substr($0, length(want) + 1, 1) == " ") { found = 1; next }
  found && /^## / { exit }
  found { print }
' CHANGELOG.md)
if [[ -z ${notes//[[:space:]]/} ]]; then
  echo "CHANGELOG.md has no section for $version" >&2
  exit 1
fi
printf '%s\n' "$notes"
