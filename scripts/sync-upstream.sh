#!/usr/bin/env bash
# Brings a fork's trunk up to date with upstream: optionally fast-forwards mirror branches and tags, then merges the
# upstream branch into a new branch of the trunk, without the paths listed in a dropped-paths file. CI tests the
# branch and a merge workflow merges it; this script only does the git work, so it can be tested against local
# repositories.
#
# Configuration comes from the environment:
#   TRUNK               the branch that carries the fork's own changes (required)
#   UPSTREAM_BRANCH     the upstream branch to merge (required)
#   UPSTREAM_REMOTE     the remote that names upstream (default: upstream)
#   ORIGIN_REMOTE       the fork's own remote (default: origin)
#   MIRROR_BRANCHES     space-separated branches to fast-forward from upstream (default: none)
#   MIRROR_TAGS         1 to push upstream's tags to origin (default: 0)
#   DROPPED_PATHS_FILE  a file listing one path per line to remove from every merge (default: none)
#   BRANCH_PREFIX       the prefix of the branch the merge is pushed to (default: sync/upstream-)
#   TRACKING_BRANCH     a branch of the fork kept equal to the upstream branch, to be proposed to the trunk as it is,
#                       instead of making a merge branch (default: none)
#
# Exit status: 0 up to date or branch pushed, 2 the merge conflicts (the merge is aborted and nothing is pushed),
# anything else is a failure. A pushed or already existing branch is reported as a BRANCH=<name> line.
set -euo pipefail

trunk="${TRUNK:?set TRUNK to the branch that carries the fork changes}"
upstream_branch="${UPSTREAM_BRANCH:?set UPSTREAM_BRANCH to the upstream branch to merge}"
upstream="${UPSTREAM_REMOTE:-upstream}"
origin="${ORIGIN_REMOTE:-origin}"
mirrors="${MIRROR_BRANCHES:-}"
mirror_tags="${MIRROR_TAGS:-0}"
dropped_file="${DROPPED_PATHS_FILE:-}"
prefix="${BRANCH_PREFIX:-sync/upstream-}"
tracking="${TRACKING_BRANCH:-}"

# Upstream's tags are fetched only to be mirrored: the fork may use the same names for its own releases, and
# fetching them would be rejected as a clobber. Without --quiet so that a rejected tag is named.
if [ "$mirror_tags" = 1 ]; then
  git fetch --tags "$upstream"
else
  git fetch --quiet --no-tags "$upstream"
fi
git fetch --quiet "$origin"

# A mirror branch only ever fast-forwards: a diverged one fails here instead of being overwritten.
for branch in $mirrors; do
  git push --quiet "$origin" "refs/remotes/$upstream/$branch:refs/heads/$branch"
done
if [ "$mirror_tags" = 1 ]; then
  git push --quiet "$origin" "refs/tags/*:refs/tags/*"
fi

target="$(git rev-parse "refs/remotes/$upstream/$upstream_branch")"
# Like a mirror, the tracking branch only ever fast-forwards. It moves even when the trunk needs nothing from it.
if [ -n "$tracking" ]; then
  git push --quiet "$origin" "$target:refs/heads/$tracking"
fi
if git merge-base --is-ancestor "$target" "refs/remotes/$origin/$trunk"; then
  echo "The $trunk branch already contains $upstream/$upstream_branch."
  exit 0
fi

if [ -n "$tracking" ]; then
  echo "BRANCH=$tracking"
  exit 0
fi

sync_branch="${prefix}${target:0:12}"
if git ls-remote --exit-code --heads "$origin" "$sync_branch" >/dev/null 2>&1; then
  echo "$sync_branch already exists on $origin."
  echo "BRANCH=$sync_branch"
  exit 0
fi

git checkout --quiet -B "$sync_branch" "refs/remotes/$origin/$trunk"
git merge --no-ff --no-commit "$target" >/dev/null 2>&1 || true

# Upstream changing a file this fork dropped is a modify/delete conflict; removing the path resolves it.
if [ -n "$dropped_file" ] && [ -f "$dropped_file" ]; then
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    git rm --quiet -rf --ignore-unmatch -- "$path"
  done < "$dropped_file"
fi

conflicts="$(git diff --name-only --diff-filter=U)"
if [ -n "$conflicts" ]; then
  echo "Merging $upstream/$upstream_branch conflicts in:" >&2
  echo "$conflicts" >&2
  git merge --abort
  git checkout --quiet --detach "refs/remotes/$origin/$trunk"
  git branch --quiet -D "$sync_branch"
  exit 2
fi

git commit --quiet -m "chore: merge $upstream/$upstream_branch at ${target:0:12}" \
  -m "Merges the upstream branch into $trunk${dropped_file:+ without the paths listed in $dropped_file}."
git push --quiet "$origin" "$sync_branch"
echo "BRANCH=$sync_branch"
