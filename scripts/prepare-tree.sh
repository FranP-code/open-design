#!/usr/bin/env bash
# prepare-tree.sh <upstream-tag> <out-dir>
#
# Produce the patched source tree for one upstream release: the fork branch
# `devbox-<version>` (= upstream tag + the fork patch commits).
#   - If the branch already exists on the fork it is reused as is.
#   - Otherwise it is created from the upstream tag by cherry-picking the patch commits of the
#     newest existing `devbox-X.Y.Z` branch (the commits not in that branch's own base tag).
#     "Keep both sides" conflicts are resolved by resolve-conflicts.py (same logic as the
#     devbox nightly, od-upgrade.sh); anything else aborts. Nothing is pushed on failure.
#   - A newly created branch is pushed to the fork (SSH deploy key, see README) unless
#     NO_BRANCH_PUSH=1.
#
# Env: PATCH_BRANCH   branch name override (default devbox-<version>); CI uses cipatch-test-<ver>
#      FORK_URL / UPSTREAM_URL   remotes (defaults: the fork over SSH, upstream over https)
#      CLONE_FILTER   git clone filter (default none = full clone)
#      NO_BRANCH_PUSH=1   do not push a newly created branch
# Output: key=value lines (commit, branch, created, base) on stdout and in $GITHUB_OUTPUT.
set -euo pipefail

TAG=${1:?usage: prepare-tree.sh <upstream-tag> <out-dir>}
OUT=${2:?usage: prepare-tree.sh <upstream-tag> <out-dir>}
HERE=$(cd "$(dirname "$0")" && pwd)
VER=${TAG#open-design-v}
BRANCH=${PATCH_BRANCH:-devbox-$VER}
FORK_URL=${FORK_URL:-git@github.com:FranP-code/open-design.git}
UPSTREAM_URL=${UPSTREAM_URL:-https://github.com/nexu-io/open-design.git}
# Full clone on purpose: a blobless clone makes git lazily fetch blobs of the upstream tag from the
# fork (the only promisor remote), which fails with "not our ref" during cherry-pick.
CLONE_FILTER=${CLONE_FILTER-}

log() { echo "[prepare-tree] $*" >&2; }
die() { echo "[prepare-tree] FAILED: $*" >&2; exit 1; }
emit() { echo "$1=$2"; [[ -n ${GITHUB_OUTPUT:-} ]] && echo "$1=$2" >> "$GITHUB_OUTPUT"; return 0; }

rm -rf "$OUT"
# shellcheck disable=SC2086
git clone -q --no-checkout $CLONE_FILTER "$FORK_URL" "$OUT"
cd "$OUT"
git config user.name "od-image-ci"
git config user.email "od-image-ci@users.noreply.github.com"
git remote add upstream "$UPSTREAM_URL"
git fetch -q upstream "refs/tags/${TAG}:refs/tags/${TAG}" --no-tags || die "upstream tag $TAG not found"

created=false
base=$TAG
if git rev-parse -q --verify "refs/remotes/origin/$BRANCH" >/dev/null; then
  log "branch $BRANCH already on the fork, reusing it"
  git checkout -q -B "$BRANCH" "origin/$BRANCH"
  git merge-base --is-ancestor "$TAG" HEAD || log "WARNING: $BRANCH does not contain $TAG (smoke test decides)"
else
  # newest existing devbox-X.Y.Z branch = source of the patch commits
  PREV=$(git for-each-ref --format='%(refname:strip=3)' 'refs/remotes/origin/devbox-*' \
    | grep -E '^devbox-[0-9]+\.[0-9]+\.[0-9]+$' | grep -vx "$BRANCH" | sort -V | tail -1 || true)
  [[ -n $PREV ]] || die "no devbox-X.Y.Z branch on the fork to take the patch from"
  PBASE=open-design-v${PREV#devbox-}
  git fetch -q upstream "refs/tags/${PBASE}:refs/tags/${PBASE}" --no-tags || die "base tag $PBASE of $PREV not found upstream"
  mapfile -t PATCH < <(git rev-list --reverse "$PBASE..origin/$PREV")
  [[ ${#PATCH[@]} -gt 0 ]] || die "$PREV has no commits on top of $PBASE"
  log "new branch $BRANCH = $TAG + ${#PATCH[@]} patch commit(s) from $PREV (base $PBASE)"
  git checkout -q -B "$BRANCH" "$TAG"
  for c in "${PATCH[@]}"; do
    subj=$(git log -1 --format=%s "$c")
    before=$(git rev-parse HEAD)
    rc=0; git cherry-pick -x "$c" >/tmp/cp.out 2>/tmp/cp.err || rc=$?
    if [[ $rc -eq 0 ]]; then
      log "applied cleanly: $subj"
      continue
    fi
    log "cherry-pick exit $rc for '$subj'"; sed 's/^/[git] /' /tmp/cp.err | tail -15 >&2
    if [[ -z $(git diff --name-only --diff-filter=U) && ! -e "$(git rev-parse --git-dir)/CHERRY_PICK_HEAD" ]]; then
      # no conflict and no pick in progress: git failed for another reason. Fail loudly with
      # the state instead of guessing; never treat a moved HEAD as success silently.
      log "no conflict and no cherry-pick in progress; HEAD $before -> $(git rev-parse HEAD)"
      die "cherry-pick of '$subj' returned $rc without a conflict (see [git] lines above)"
    fi
    if python3 "$HERE/resolve-conflicts.py" >&2; then
      git add -A
      GIT_EDITOR=true git cherry-pick --continue >/dev/null 2>&1 \
        || { git cherry-pick --abort || true; die "cherry-pick of '$subj' failed after conflict resolution"; }
      log "applied with conflicts resolved (keep both sides): $subj"
    else
      git cherry-pick --abort || true
      die "patch commit '$subj' does not apply to $TAG; needs a person"
    fi
  done
  created=true
  base=$PBASE
fi

COMMIT=$(git rev-parse HEAD)
git checkout -q -f "$BRANCH"

if [[ $created == true && ${NO_BRANCH_PUSH:-0} != 1 ]]; then
  log "pushing $BRANCH to the fork"
  git push -q origin "refs/heads/$BRANCH:refs/heads/$BRANCH"
fi
emit commit "$COMMIT"
emit branch "$BRANCH"
emit created "$created"
emit patch_source "$base"
