#!/usr/bin/env bash
# Exercises `shared-scripts/commit-and-push.sh` against a local bare remote: a plain push, nothing
# to commit, a concurrent push to other files (rebased and pushed), a concurrent push to the same
# file (skipped with a warning, remote untouched) and a rejection that is not a race (fails).
set -u -o pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
readonly REPO_ROOT
readonly SCRIPT="${REPO_ROOT}/shared-scripts/commit-and-push.sh"

WORK=$(mktemp -d)
readonly WORK
trap '/bin/rm -rf "${WORK}"' EXIT

fail() {
  printf 'not ok - %s\n' "$1" >&2
  exit 1
}

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
export PUSH_RETRY_DELAY_SECONDS=0

# A fresh bare remote with one commit, a CI clone and an agent clone of it.
setup() {
  /bin/rm -rf "${WORK:?}/case"
  mkdir -p "${WORK}/case"
  git init -q --bare -b main "${WORK}/case/remote.git"
  git clone -q "${WORK}/case/remote.git" "${WORK}/case/seed" 2>/dev/null
  printf 'v1\n' > "${WORK}/case/seed/Package.resolved"
  printf 'code\n' > "${WORK}/case/seed/Source.swift"
  git -C "${WORK}/case/seed" add -A
  git -C "${WORK}/case/seed" commit -q -m initial
  git -C "${WORK}/case/seed" push -q origin main
  git clone -q "${WORK}/case/remote.git" "${WORK}/case/ci"
  git clone -q "${WORK}/case/remote.git" "${WORK}/case/agent"
}

agent_commits() {
  printf '%s\n' "$2" > "${WORK}/case/agent/$1"
  git -C "${WORK}/case/agent" commit -q -am "agent change"
  git -C "${WORK}/case/agent" push -q origin main
}

remote_file() {
  git -C "${WORK}/case/remote.git" show "main:$1"
}

# Plain push.
setup
printf 'v2\n' > "${WORK}/case/ci/Package.resolved"
(cd "${WORK}/case/ci" && "${SCRIPT}" "Updated dependencies") >/dev/null 2>&1 || fail "plain push failed"
[[ "$(remote_file Package.resolved)" == "v2" ]] || fail "plain push did not reach the remote"
printf 'ok - a change is committed and pushed\n'

# Nothing to commit.
setup
before=$(git -C "${WORK}/case/remote.git" rev-parse main)
output=$(cd "${WORK}/case/ci" && "${SCRIPT}" "Updated dependencies" 2>&1) || fail "empty run failed"
[[ "${output}" == *"No changes to commit."* ]] || fail "empty run printed ${output@Q}"
[[ "$(git -C "${WORK}/case/remote.git" rev-parse main)" == "${before}" ]] || fail "empty run moved main"
printf 'ok - nothing is pushed when nothing changed\n'

# Concurrent push to other files: rebased and pushed on top.
setup
agent_commits Source.swift "agent code"
printf 'v2\n' > "${WORK}/case/ci/Package.resolved"
(cd "${WORK}/case/ci" && "${SCRIPT}" "Updated dependencies") >/dev/null 2>&1 || fail "rebased push failed"
[[ "$(remote_file Package.resolved)" == "v2" ]] || fail "rebased push lost the update"
[[ "$(remote_file Source.swift)" == "agent code" ]] || fail "rebased push lost the agent's change"
[[ "$(git -C "${WORK}/case/remote.git" log -1 --format=%s main)" == "Updated dependencies" ]] ||
  fail "the update is not on top of the agent's commit"
[[ "$(git -C "${WORK}/case/remote.git" rev-list --count --merges main)" == "0" ]] || fail "a merge commit was pushed"
printf 'ok - a concurrent push to other files is rebased over\n'

# Concurrent push to the same file: skipped with a warning, remote keeps the agent's version.
setup
agent_commits Package.resolved "agent v3"
printf 'v2\n' > "${WORK}/case/ci/Package.resolved"
output=$(cd "${WORK}/case/ci" && "${SCRIPT}" "Updated dependencies" 2>&1) || fail "conflicting run failed"
[[ "${output}" == *"::warning::"* ]] || fail "conflicting run printed no warning"
[[ "$(remote_file Package.resolved)" == "agent v3" ]] || fail "conflicting run changed the remote"
[[ ! -d "${WORK}/case/ci/.git/rebase-merge" && ! -d "${WORK}/case/ci/.git/rebase-apply" ]] ||
  fail "conflicting run left a rebase in progress"
printf 'ok - a conflicting concurrent push skips the run\n'

# A rejection that is not a race fails at once.
setup
cat > "${WORK}/case/remote.git/hooks/pre-receive" <<'HOOK'
#!/usr/bin/env bash
exit 1
HOOK
chmod +x "${WORK}/case/remote.git/hooks/pre-receive"
printf 'v2\n' > "${WORK}/case/ci/Package.resolved"
output=$(cd "${WORK}/case/ci" && "${SCRIPT}" "Updated dependencies" 2>&1) && fail "rejected push succeeded"
[[ "${output}" == *"not a concurrent push"* ]] || fail "rejected push printed ${output@Q}"
printf 'ok - a rejection that is not a race fails without retrying\n'
