#!/usr/bin/env bash
# Commit every change in the workspace and push it to the checked-out branch, rebasing onto the
# remote when someone else pushed while the job ran.
#
# The dependency update jobs check out the branch, then resolve, build and test for several
# minutes. Coding agents push straight to `main` in the meantime, and a plain `git push` was then
# rejected as non-fast-forward. A rejected push is retried after rebasing onto the fetched
# branch. A rebase that conflicts means the branch changed the same files (both sides updated the
# lockfiles): the run is skipped with a warning, and the next scheduled run updates on top of it.
# A rejection that is not a race (the remote is already contained in HEAD) fails at once.
# Never force-pushes.
#
# Usage: commit-and-push.sh <commit message>
# Environment: PUSH_ATTEMPTS (default 5), PUSH_RETRY_DELAY_SECONDS (default 5, multiplied by the
# attempt number).
set -euo pipefail

if [[ $# -ne 1 || -z "$1" ]]; then
  echo "usage: commit-and-push.sh <commit message>" >&2
  exit 64
fi
readonly MESSAGE="$1"
readonly ATTEMPTS="${PUSH_ATTEMPTS:-5}"
readonly DELAY="${PUSH_RETRY_DELAY_SECONDS:-5}"

branch=$(git symbolic-ref --quiet --short HEAD) || {
  echo "::error::HEAD is detached; there is no branch to push to."
  exit 1
}
readonly branch

git config user.name "github-actions[bot]"
git config user.email "github-actions[bot]@users.noreply.github.com"
git add -A
if git diff --staged --quiet; then
  echo "No changes to commit."
  exit 0
fi
git commit -m "${MESSAGE}"

for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
  if git push origin "HEAD:refs/heads/${branch}"; then
    exit 0
  fi

  git fetch origin "${branch}"
  if git merge-base --is-ancestor "origin/${branch}" HEAD; then
    echo "::error::Push to ${branch} was rejected although HEAD already contains origin/${branch}; this is not a concurrent push."
    exit 1
  fi
  if ((attempt == ATTEMPTS)); then
    break
  fi

  echo "Push rejected because ${branch} moved (attempt ${attempt} of ${ATTEMPTS}); rebasing onto origin/${branch}."
  if ! git rebase "origin/${branch}"; then
    git rebase --abort
    echo "::warning::${branch} changed the same files while this job ran; skipping the push. The next scheduled run picks up any remaining updates."
    exit 0
  fi
  sleep $((attempt * DELAY))
done

echo "::error::Push to ${branch} was still rejected after ${ATTEMPTS} attempts."
exit 1
