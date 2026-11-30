#!/usr/bin/env bash
# Every step of action.yml that calls gh must pin the repository: in a fork gh defaults to the parent repository,
# so an unpinned call would open a label, pull request or issue there instead of in the fork.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
action="$here/action.yml"

with_token="$(grep -c 'GH_TOKEN:' "$action")"
with_repo="$(grep -c 'GH_REPO:' "$action")"
if [ "$with_token" -eq 0 ]; then
  echo "FAIL  no step sets GH_TOKEN, so the check would pass for the wrong reason"
  exit 1
fi
if [ "$with_token" -ne "$with_repo" ]; then
  echo "FAIL  $with_token step(s) set GH_TOKEN but $with_repo set GH_REPO"
  exit 1
fi
echo "PASS  every step that calls gh pins GH_REPO ($with_repo)"
