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

# The workflow token is refused by the GraphQL issue mutations in some repositories, while the REST issue endpoints accept it, so the
# conflict report reaches issues through gh api and never through gh issue create or gh issue comment.
if grep -qE 'gh issue (create|comment|list)' "$action"; then
  echo "FAIL  the conflict report calls a gh issue subcommand, which uses GraphQL"
  exit 1
fi
# The pattern is the literal text $GH_REPO in action.yml, so it is deliberately not expanded.
# shellcheck disable=SC2016
if ! grep -qF 'repos/$GH_REPO/issues' "$action"; then
  echo "FAIL  the conflict report does not call the REST issues endpoint"
  exit 1
fi
echo "PASS  the conflict report uses the REST issues endpoint"

# A repository with Issues disabled answers every issues endpoint with HTTP 410, so the conflict report reads has_issues first and
# fails the run with the log in the step summary instead of calling them. The check must come before the first issues call.
# shellcheck disable=SC2016
has_issues_line="$(grep -nF 'gh api "repos/$GH_REPO" --jq .has_issues' "$action" | head -n1 | cut -d: -f1 || true)"
# shellcheck disable=SC2016
first_issues_line="$(grep -nF 'repos/$GH_REPO/issues' "$action" | head -n1 | cut -d: -f1 || true)"
if [ -z "$has_issues_line" ]; then
  echo "FAIL  the conflict report never reads has_issues, so it calls the issues endpoint when Issues are disabled"
  exit 1
fi
if [ "$has_issues_line" -ge "$first_issues_line" ]; then
  echo "FAIL  has_issues is read after the first issues call"
  exit 1
fi
if ! grep -qF 'GITHUB_STEP_SUMMARY' "$action"; then
  echo "FAIL  the Issues-disabled path does not write the conflict log to the step summary"
  exit 1
fi
echo "PASS  the conflict report checks has_issues before calling the issues endpoint"
