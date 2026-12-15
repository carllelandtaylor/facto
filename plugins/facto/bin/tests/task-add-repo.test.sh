#!/bin/bash
# task-add-repo.test.sh — tests for bin/task-add-repo.sh
#
# Builds a fake workspace in a throwaway temp dir with file:// bare remotes
# (alpha on main, beta on master), a task directory with task.json, and stub
# setup hooks. Touches no network and nothing outside its temp dir.

set -uo pipefail  # not -e: run every case and tally failures

_TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_SCRIPT="${_TEST_DIR}/../task-add-repo.sh"

if [[ ! -x "$_SCRIPT" ]]; then
  echo "FAIL: script under test not found or not executable: $_SCRIPT" >&2
  exit 1
fi

_TMP="$(mktemp -d)"
trap 'rm -rf "$_TMP"' EXIT
_TMP="$(cd -P "$_TMP" && pwd -P)"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

# Bare remotes, each seeded with one commit on its default branch.
_mkremote() { # <name> <branch>
  local seed="$_TMP/seed-$1"
  git init --quiet --initial-branch="$2" "$seed"
  echo "$1" > "$seed/README.md"
  git -C "$seed" add README.md
  git -C "$seed" commit --quiet -m "init $1"
  git clone --quiet --bare "$seed" "$_TMP/remotes/$1.git"
}
mkdir -p "$_TMP/remotes"
_mkremote alpha main
_mkremote beta master
_mkremote gamma main

_BRANCH="feat/UNKNOWN-demo"
_WS="$_TMP/ws"
_TASK="$_WS/.facto/worktrees/UNKNOWN-demo"
mkdir -p "$_TASK"
printf '{"clone_url": "file://%s/remotes/{repo}.git"}\n' "$_TMP" > "$_WS/.facto/workspace.json"
printf '{"slug":"UNKNOWN-demo","branch":"%s","index":3,"started_at":"x"}\n' "$_BRANCH" > "$_TASK/task.json"

# alpha is already cloned (with only upstream, as task-add-repo.sh would do).
git clone --quiet --origin upstream "file://$_TMP/remotes/alpha.git" "$_WS/alpha"

_FAILS=0
_PASSES=0
_ok()   { echo "PASS: $1"; _PASSES=$((_PASSES + 1)); }
_fail() { echo "FAIL: $1 — $2"; _FAILS=$((_FAILS + 1)); }
_check() { # <label> <condition-exit-code> [detail]
  if [[ "$2" -eq 0 ]]; then _ok "$1"; else _fail "$1" "${3:-}"; fi
}

_out="" _rc=0
_run() { # <cwd> args...  — runs the script, capturing $_out and $_rc
  local cwd="$1"; shift
  _out="$(cd "$cwd" && "$_SCRIPT" "$@" 2>&1)"; _rc=$?
}

# --- never-cloned repo: clones with only upstream, worktree from upstream/master ---
_run "$_TASK" beta
_check "never-cloned: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ -d "$_WS/beta/.git" ]]; _check "never-cloned: cloned into workspace" $?
[[ "$(git -C "$_WS/beta" remote)" == "upstream" ]]; _check "never-cloned: only an upstream remote" $?
[[ "$(git -C "$_TASK/beta" rev-parse --abbrev-ref HEAD)" == "$_BRANCH" ]]; _check "never-cloned: worktree on task branch" $?
[[ "$(git -C "$_TASK/beta" rev-parse HEAD)" == "$(git -C "$_WS/beta" rev-parse upstream/master)" ]]; _check "never-cloned: branch starts at upstream/master" $?
[[ -z "$(git -C "$_TASK/beta" config --get branch.$_BRANCH.remote || true)" ]]; _check "never-cloned: branch has no upstream tracking" $?
[[ "$(tail -n1 <<<"$_out")" == "$_TASK/beta" ]]; _check "never-cloned: prints worktree path" $? "out=$_out"

# --- already-cloned repo: only the worktree ---
_run "$_TASK" alpha
_check "already-cloned: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ "$(git -C "$_TASK/alpha" rev-parse --abbrev-ref HEAD)" == "$_BRANCH" ]]; _check "already-cloned: worktree on task branch" $?
[[ "$(git -C "$_WS/alpha" remote)" == "upstream" ]]; _check "already-cloned: remotes untouched" $?

# --- adding twice is a no-op ---
_before="$(git -C "$_WS/alpha" worktree list)"
_run "$_TASK" alpha
_check "twice: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ "$_out" == *"already in this task"* ]]; _check "twice: says already in the task" $? "out=$_out"
[[ "$(git -C "$_WS/alpha" worktree list)" == "$_before" ]]; _check "twice: worktrees unchanged" $?

# --- a non-repo path in the task directory is not "already in this task" ---
mkdir -p "$_TASK/planning"
for _name in planning task.json; do
  _run "$_TASK" "$_name"
  [[ "$_rc" -ne 0 && "$_out" != *"already in this task"* ]]; _check "reserved name '$_name': errors" $? "rc=$_rc out=$_out"
done
[[ ! -e "$_WS/planning" && ! -e "$_WS/task.json" ]]; _check "reserved names: nothing cloned" $?

# --- works from inside a member worktree too ---
_run "$_TASK/alpha" alpha
_check "from member worktree: exits 0" "$_rc" "rc=$_rc out=$_out"

# --- running outside a task errors ---
_run "$_WS" gamma
[[ "$_rc" -ne 0 ]]; _check "workspace root (no task): errors" $? "rc=$_rc"
[[ ! -e "$_WS/gamma" ]]; _check "workspace root (no task): nothing cloned" $?
_run "$_TMP" gamma
[[ "$_rc" -ne 0 ]]; _check "outside any workspace: errors" $? "rc=$_rc"

# --- invalid names ---
for _bad in "a/b" "../x" ".." "." "a b" 'a;b' ""; do
  _run "$_TASK" "$_bad"
  [[ "$_rc" -ne 0 ]]; _check "invalid name '$_bad': errors" $? "rc=$_rc"
done
_out="$(cd "$_TASK" && "$_SCRIPT" 2>&1)"; _rc=$?
[[ "$_rc" -ne 0 ]]; _check "no argument: errors" $?

# --- task.json problems ---
_T2="$_WS/.facto/worktrees/UNKNOWN-nojson"; mkdir -p "$_T2"
_run "$_T2" gamma
[[ "$_rc" -ne 0 ]]; _check "missing task.json: errors" $?
echo '{"slug":"x"}' > "$_T2/task.json"
_run "$_T2" gamma
[[ "$_rc" -ne 0 ]]; _check "task.json without branch: errors" $?
[[ ! -e "$_WS/gamma" ]]; _check "preflight failures clone nothing" $?

# --- existing non-git directory errors ---
mkdir "$_WS/notgit"
_run "$_TASK" notgit
[[ "$_rc" -ne 0 && "$_out" == *"not a git repository"* ]]; _check "non-git directory in workspace: errors" $? "rc=$_rc out=$_out"

# --- existing branch name errors ---
_T3="$_WS/.facto/worktrees/UNKNOWN-clash"; mkdir -p "$_T3"
printf '{"slug":"UNKNOWN-clash","branch":"keep-me","index":4}\n' > "$_T3/task.json"
git -C "$_WS/alpha" branch keep-me upstream/main
_run "$_T3" alpha
[[ "$_rc" -ne 0 && "$_out" == *"keep-me"* ]]; _check "existing branch: errors naming the branch" $? "rc=$_rc out=$_out"
[[ ! -e "$_T3/alpha" ]]; _check "existing branch: no worktree created" $?

# --- hook receives env and args ---
cat > "$_WS/.facto/worktree-setup.sh" <<'HOOK'
#!/bin/bash
{
  echo "ARG1=$1"
  echo "DIR=$FACTO_TASK_DIR"
  echo "SLUG=$FACTO_TASK_SLUG"
  echo "INDEX=$FACTO_TASK_INDEX"
  echo "EVENT=$FACTO_TASK_EVENT"
  echo "REPO=$FACTO_TASK_REPO"
  echo "REPOS=$(echo "$FACTO_TASK_REPOS" | paste -sd,)"
} > "$(dirname "$0")/hook.out"
HOOK
_run "$_TASK" gamma
_check "hook: exits 0" "$_rc" "rc=$_rc out=$_out"
_h="$_WS/.facto/hook.out"
grep -qx "ARG1=$_TASK" "$_h"; _check "hook: \$1 is the task dir" $?
grep -qx "DIR=$_TASK" "$_h"; _check "hook: FACTO_TASK_DIR" $?
grep -qx "SLUG=UNKNOWN-demo" "$_h"; _check "hook: FACTO_TASK_SLUG" $?
grep -qx "INDEX=3" "$_h"; _check "hook: FACTO_TASK_INDEX" $?
grep -qx "EVENT=add-repo" "$_h"; _check "hook: FACTO_TASK_EVENT" $?
grep -qx "REPO=gamma" "$_h"; _check "hook: FACTO_TASK_REPO" $?
grep -qx "REPOS=alpha,beta,gamma" "$_h"; _check "hook: FACTO_TASK_REPOS lists member names after the add" $? "$(cat "$_h")"

# --- existing clone whose upstream cannot be reached: warns, uses local refs ---
git clone --quiet --origin upstream "file://$_TMP/remotes/alpha.git" "$_WS/offline"
git -C "$_WS/offline" remote set-url upstream "file://$_TMP/remotes/does-not-exist.git"
_run "$_TASK" offline
_check "unreachable upstream: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ "$_out" == *"could not fetch"* ]]; _check "unreachable upstream: warns" $? "out=$_out"
[[ -e "$_TASK/offline/.git" ]]; _check "unreachable upstream: worktree created" $?

# --- failing hook: exit 1, worktree left in place ---
printf '#!/bin/bash\necho hook-says-boom\nexit 7\n' > "$_WS/.facto/worktree-setup.sh"
git clone --quiet --origin upstream "file://$_TMP/remotes/alpha.git" "$_WS/delta" 2>/dev/null
_run "$_TASK" delta
[[ "$_rc" -eq 1 ]]; _check "failing hook: exits 1" $? "rc=$_rc"
[[ "$_out" == *"hook-says-boom"* && "$_out" == *"SETUP FAILED"* ]]; _check "failing hook: shows hook output and banner" $? "out=$_out"
[[ "$(git -C "$_TASK/delta" rev-parse --abbrev-ref HEAD)" == "$_BRANCH" ]]; _check "failing hook: worktree left in place" $?
[[ "$_out" == *"FACTO_TASK_INDEX=3"* && "$_out" == *"FACTO_TASK_EVENT=add-repo FACTO_TASK_REPO=delta"* ]]; _check "failing hook: re-run hint sets the hook's variables" $? "out=$_out"

# --- no hook file: silent ---
rm "$_WS/.facto/worktree-setup.sh"
git clone --quiet --origin upstream "file://$_TMP/remotes/alpha.git" "$_WS/eps"
_run "$_TASK" eps
[[ "$_rc" -eq 0 && "$_out" != *"hook"* ]]; _check "no hook: skipped silently" $? "rc=$_rc out=$_out"

# --- --base: new task branch from a chosen remote branch, base recorded ---
_mkremote zeta main
git -C "$_TMP/seed-zeta" branch 2.9.x
echo older > "$_TMP/seed-zeta/OLD"; git -C "$_TMP/seed-zeta" add OLD; git -C "$_TMP/seed-zeta" commit --quiet -m old
git -C "$_TMP/seed-zeta" push --quiet "$_TMP/remotes/zeta.git" main 2.9.x 2>/dev/null
git -C "$_TMP/seed-zeta" checkout --quiet -b pr-branch 2.9.x
echo pr > "$_TMP/seed-zeta/PR"; git -C "$_TMP/seed-zeta" add PR; git -C "$_TMP/seed-zeta" commit --quiet -m pr
git -C "$_TMP/seed-zeta" push --quiet "$_TMP/remotes/zeta.git" pr-branch 2>/dev/null
_run "$_TASK" zeta --base 2.9.x
_check "--base: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ "$(git -C "$_TASK/zeta" rev-parse --abbrev-ref HEAD)" == "$_BRANCH" ]]; _check "--base: worktree on the task branch" $?
[[ "$(git -C "$_TASK/zeta" rev-parse HEAD)" == "$(git -C "$_WS/zeta" rev-parse upstream/2.9.x)" ]]; _check "--base: bare name resolves on upstream" $?
[[ "$(git -C "$_WS/zeta" config --get "branch.$_BRANCH.facto-base")" == "upstream/2.9.x" ]]; _check "--base: base recorded" $?
[[ "$(tail -n1 <<<"$_out")" == "$_TASK/zeta" ]]; _check "--base: still prints the worktree path last" $? "out=$_out"

# --base on a repo already in the task only records the base
_run "$_TASK" zeta --base upstream/main
_check "--base again: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ "$(git -C "$_WS/zeta" config --get "branch.$_BRANCH.facto-base")" == "upstream/main" ]]; _check "--base again: base re-recorded" $?
[[ "$(git -C "$_TASK/zeta" rev-parse HEAD)" == "$(git -C "$_WS/zeta" rev-parse upstream/2.9.x)" ]]; _check "--base again: branch not moved" $?
_run "$_TASK" zeta --base nope
[[ "$_rc" -ne 0 && "$_out" == *"not a remote-tracking branch"* ]]; _check "--base again with unknown ref: errors" $? "rc=$_rc out=$_out"
_run "$_TASK" zeta --branch pr-branch
[[ "$_rc" -ne 0 ]]; _check "--branch on a repo already in the task: errors" $? "rc=$_rc out=$_out"

# --base with an unknown ref errors and creates no worktree
_T4="$_WS/.facto/worktrees/UNKNOWN-t4"; mkdir -p "$_T4"
printf '{"slug":"UNKNOWN-t4","branch":"feat/UNKNOWN-t4","index":5}\n' > "$_T4/task.json"
_run "$_T4" zeta --base no-such-branch
[[ "$_rc" -ne 0 && "$_out" == *"no-such-branch"* ]]; _check "--base unknown: errors naming it" $? "rc=$_rc out=$_out"
[[ ! -e "$_T4/zeta" ]]; _check "--base unknown: no worktree" $?

# --branch: an existing remote branch becomes a local tracking branch
_run "$_T4" zeta --branch pr-branch
_check "--branch remote: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ "$(git -C "$_T4/zeta" rev-parse --abbrev-ref HEAD)" == "pr-branch" ]]; _check "--branch remote: on that branch" $?
[[ "$(git -C "$_T4/zeta" rev-parse --abbrev-ref '@{upstream}')" == "upstream/pr-branch" ]]; _check "--branch remote: tracks it" $?
[[ -z "$(git -C "$_WS/zeta" config --get branch.pr-branch.facto-base || true)" ]]; _check "--branch without --base: records nothing" $?

# --branch refuses a branch checked out in another task
_T5="$_WS/.facto/worktrees/UNKNOWN-t5"; mkdir -p "$_T5"
printf '{"slug":"UNKNOWN-t5","branch":"feat/UNKNOWN-t5","index":6}\n' > "$_T5/task.json"
_run "$_T5" zeta --branch pr-branch
[[ "$_rc" -ne 0 && "$_out" == *"already checked out at $_T4/zeta"* ]]; _check "--branch in use: errors naming the worktree" $? "rc=$_rc out=$_out"
[[ ! -e "$_T5/zeta" ]]; _check "--branch in use: no worktree" $?

# --branch: an existing local branch, with --base recording its base
git -C "$_WS/zeta" branch local-only upstream/2.9.x
_run "$_T5" zeta --branch local-only --base upstream/2.9.x
_check "--branch local + --base: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ "$(git -C "$_T5/zeta" rev-parse --abbrev-ref HEAD)" == "local-only" ]]; _check "--branch local: on that branch" $?
[[ "$(git -C "$_WS/zeta" config --get branch.local-only.facto-base)" == "upstream/2.9.x" ]]; _check "--branch + --base: base recorded" $?

# --branch that exists nowhere errors
_T6="$_WS/.facto/worktrees/UNKNOWN-t6"; mkdir -p "$_T6"
printf '{"slug":"UNKNOWN-t6","branch":"feat/UNKNOWN-t6","index":7}\n' > "$_T6/task.json"
_run "$_T6" zeta --branch ghost
[[ "$_rc" -ne 0 && "$_out" == *"no branch 'ghost'"* ]]; _check "--branch missing: errors" $? "rc=$_rc out=$_out"
[[ ! -e "$_T6/zeta" ]]; _check "--branch missing: no worktree" $?

# option errors
_run "$_T6" zeta --base
[[ "$_rc" -ne 0 ]]; _check "--base without a value: errors" $?
_run "$_T6" zeta --bogus x
[[ "$_rc" -ne 0 ]]; _check "unknown option: errors" $?
_run "$_T6" zeta --branch 'bad..name'
[[ "$_rc" -ne 0 && "$_out" == *"invalid branch name"* ]]; _check "invalid --branch name: errors" $? "rc=$_rc out=$_out"

echo ""
echo "Results: $_PASSES passed, $_FAILS failed"
[[ "$_FAILS" -eq 0 ]]
