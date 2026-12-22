#!/usr/bin/env bash
# Tests scripts/sync-upstream.sh against throwaway local repositories.
# shellcheck disable=SC2016,SC2034  # check conditions are eval strings: expanded and read only when they run
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$here/scripts/sync-upstream.sh"
failures=0

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export TRUNK=claude-pool UPSTREAM_BRANCH=main MIRROR_BRANCHES=main MIRROR_TAGS=1 DROPPED_PATHS_FILE=.claude-pool/dropped-paths

pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

# Builds upstream.git and origin.git (the copy) plus a working clone with both remotes.
# The trunk is upstream main plus one patch commit that also removes a workflow the copy drops.
setup() {
  root="$(mktemp -d)"
  git init -q --bare -b main "$root/upstream.git"
  git init -q --bare -b main "$root/origin.git"
  git clone -q "$root/upstream.git" "$root/seed" 2>/dev/null
  (
    cd "$root/seed"
    mkdir -p .github/workflows
    printf 'one\ntwo\nthree\n' > a.txt
    printf 'name: release\n' > .github/workflows/release.yaml
    git add . && git commit -q -m 'initial'
    git branch -M main
    git push -q origin main
    git push -q "$root/origin.git" main
    git checkout -q -b claude-pool
    mkdir -p .claude-pool
    printf '.github/workflows/release.yaml\n' > .claude-pool/dropped-paths
    git rm -q .github/workflows/release.yaml
    printf 'patch\n' > patch.txt
    git add . && git commit -q -m 'patch'
    git push -q "$root/origin.git" claude-pool
  )
  git clone -q "$root/origin.git" "$root/work" 2>/dev/null
  (cd "$root/work" && git remote add upstream "$root/upstream.git" && git checkout -q claude-pool)
}

upstream_commit() { # message, then a shell snippet run in a checkout of upstream main
  (
    cd "$root/seed"
    git checkout -q main
    eval "$2"
    git add . && git commit -q -m "$1"
    git push -q origin main
  )
}

run_sync() { (cd "$root/work" && bash "$script") ; }

# 1. Already up to date: no branch is created.
setup
out="$(run_sync 2>&1)" || true
check 'up to date: reports it and creates no sync branch' \
  '[[ "$out" == *"already contains"* ]] && [ -z "$(git -C "$root/origin.git" branch --list "sync/*")" ]'

# 2. A clean upstream change becomes a merge on a new branch that keeps the patch.
setup
upstream_commit 'add b' 'printf "b\n" > b.txt'
out="$(run_sync 2>&1)" || true
branch="$(printf '%s\n' "$out" | sed -n 's/^BRANCH=//p')"
check 'clean change: a sync branch is pushed' '[ -n "$branch" ] && git -C "$root/origin.git" rev-parse --verify -q "refs/heads/$branch" >/dev/null'
check 'clean change: it holds upstream and the patch' \
  'git -C "$root/origin.git" cat-file -e "$branch:b.txt" && git -C "$root/origin.git" cat-file -e "$branch:patch.txt"'
check 'clean change: it is a merge commit' \
  '[ "$(git -C "$root/origin.git" rev-list --parents -n1 "$branch" | wc -w)" -eq 3 ]'
check 'clean change: the mirror branch followed upstream' \
  '[ "$(git -C "$root/origin.git" rev-parse main)" = "$(git -C "$root/upstream.git" rev-parse main)" ]'
check 'clean change: running again reuses the branch' \
  '[[ "$(run_sync)" == *"already exists"* ]]'

# 3. Upstream editing a file the copy dropped does not conflict and the file stays dropped.
setup
upstream_commit 'change release' 'printf "name: release v2\n" > .github/workflows/release.yaml'
out="$(run_sync 2>&1)" || true
branch="$(printf '%s\n' "$out" | sed -n 's/^BRANCH=//p')"
check 'dropped path: the sync branch is pushed' '[ -n "$branch" ]'
check 'dropped path: the file is still absent' '! git -C "$root/origin.git" cat-file -e "$branch:.github/workflows/release.yaml" 2>/dev/null'

# 4. A real conflict aborts, pushes nothing and leaves a clean checkout.
setup
(
  cd "$root/work"
  printf 'one\nTWO\nthree\n' > a.txt
  git commit -q -am 'edit a in the patch'
  git push -q origin claude-pool
)
upstream_commit 'edit a upstream' 'printf "one\ntwo changed\nthree\n" > a.txt'
status=0
out="$(run_sync 2>&1)" || status=$?
check 'conflict: exits with 2' '[ "$status" = 2 ]'
check 'conflict: names the file' '[[ "$out" == *"a.txt"* ]]'
check 'conflict: pushes no sync branch' '[ -z "$(git -C "$root/origin.git" branch --list "sync/*")" ]'
check 'conflict: leaves the checkout clean' '[ -z "$(git -C "$root/work" status --porcelain)" ]'

# 5. A mirror branch that has diverged is never overwritten.
setup
upstream_commit 'add b' 'printf "b\n" > b.txt'
(
  cd "$root/work"
  git checkout -q -b mirror-edit main
  printf 'x\n' > x.txt
  git add . && git commit -q -m 'diverge the mirror'
  git push -q origin mirror-edit:main
  git checkout -q claude-pool
)
status=0
run_sync >/dev/null 2>&1 || status=$?
check 'diverged mirror: the sync fails' '[ "$status" != 0 ]'
check 'diverged mirror: the diverged commit is kept' 'git -C "$root/origin.git" cat-file -e main:x.txt'

# 6. The branch prefix is configurable.
setup
upstream_commit 'add b' 'printf "b\n" > b.txt'
out="$(BRANCH_PREFIX=reconcile/upstream- run_sync 2>&1)" || true
check 'prefix: the branch uses the configured prefix' '[[ "$out" == *"BRANCH=reconcile/upstream-"* ]]'

# 7. With no mirrors, no tags and no dropped-paths file, only the merge branch is pushed.
setup
upstream_commit 'add b' 'printf "b\n" > b.txt'
(cd "$root/seed" && git tag v1 && git push -q origin v1)
out="$(MIRROR_BRANCHES='' MIRROR_TAGS=0 DROPPED_PATHS_FILE='' run_sync 2>&1)" || true
branch="$(printf '%s\n' "$out" | sed -n 's/^BRANCH=//p')"
check 'minimal: the merge branch is pushed' '[ -n "$branch" ]'
check 'minimal: the origin main branch is untouched' \
  '[ "$(git -C "$root/origin.git" rev-parse main)" != "$(git -C "$root/upstream.git" rev-parse main)" ]'
check 'minimal: no tag is mirrored' '[ -z "$(git -C "$root/origin.git" tag --list v1)" ]'

# 8. Mirrored tags reach the fork when asked for.
setup
upstream_commit 'add b' 'printf "b\n" > b.txt'
(cd "$root/seed" && git tag v1 && git push -q origin v1)
run_sync >/dev/null 2>&1 || true
check 'tags: an upstream tag is mirrored' '[ -n "$(git -C "$root/origin.git" tag --list v1)" ]'

# 9. A tracking branch follows upstream and is reported for one long-lived pull request.
setup
upstream_commit 'add b' 'printf "b\n" > b.txt'
out="$(TRACKING_BRANCH=upstream MIRROR_BRANCHES='' run_sync 2>&1)" || true
check 'tracking: reports the tracking branch' '[[ "$out" == *"BRANCH=upstream"* ]]'
check 'tracking: the branch equals upstream' \
  '[ "$(git -C "$root/origin.git" rev-parse upstream)" = "$(git -C "$root/upstream.git" rev-parse main)" ]'
check 'tracking: makes no merge branch' '[ -z "$(git -C "$root/origin.git" branch --list "sync/*")" ]'
upstream_commit 'add c' 'printf "c\n" > c.txt'
out="$(TRACKING_BRANCH=upstream MIRROR_BRANCHES='' run_sync 2>&1)" || true
check 'tracking: a later run advances the same branch' \
  '[ "$(git -C "$root/origin.git" rev-parse upstream)" = "$(git -C "$root/upstream.git" rev-parse main)" ]'

# 10. A trunk that already contains upstream still has its tracking branch updated, with nothing to open.
setup
out="$(TRACKING_BRANCH=upstream MIRROR_BRANCHES='' run_sync 2>&1)" || true
check 'tracking, up to date: the branch is created' 'git -C "$root/origin.git" rev-parse --verify -q refs/heads/upstream >/dev/null'
check 'tracking, up to date: reports no branch to open' '[[ "$out" != *"BRANCH="* ]]'

# 12. Without tag mirroring, a fork tag that upstream uses for another commit does not stop the sync.
setup
upstream_commit 'add b' 'printf "b\n" > b.txt'
(cd "$root/seed" && git tag v1 && git push -q origin v1)
(cd "$root/work" && git tag v1 && git push -q origin v1)
status=0
out="$(TRACKING_BRANCH=upstream MIRROR_BRANCHES='' MIRROR_TAGS=0 run_sync 2>&1)" || status=$?
check 'tag clash: the sync succeeds' '[ "$status" = 0 ]'
check 'tag clash: the tracking branch equals upstream' \
  '[ "$(git -C "$root/origin.git" rev-parse upstream)" = "$(git -C "$root/upstream.git" rev-parse main)" ]'
check 'tag clash: the fork keeps its tag' '[ "$(git -C "$root/work" rev-parse v1)" != "$(git -C "$root/upstream.git" rev-parse v1)" ]'

# 13. With tag mirroring, a clashing tag fails and says which.
setup
upstream_commit 'add b' 'printf "b\n" > b.txt'
(cd "$root/seed" && git tag v1 && git push -q origin v1)
(cd "$root/work" && git tag v1)
status=0
out="$(run_sync 2>&1)" || status=$?
check 'mirrored tag clash: the sync fails' '[ "$status" != 0 ]'
check 'mirrored tag clash: names the tag' '[[ "$out" == *"v1"* ]]'

# 11. A missing required setting fails loudly.
setup
status=0
(cd "$root/work" && env -u TRUNK bash "$script") >/dev/null 2>&1 || status=$?
check 'configuration: a missing TRUNK fails' '[ "$status" != 0 ]'

if [ "$failures" -ne 0 ]; then
  printf '%s check(s) failed\n' "$failures"
  exit 1
fi
