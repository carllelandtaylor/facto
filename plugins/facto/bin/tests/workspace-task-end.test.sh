#!/bin/bash
# workspace-task-end.test.sh — tests for the workspace branch of bin/task-end.sh
#
# Builds a fresh fake workspace per case in a throwaway temp dir, with file://
# bare remotes, a stub gh on PATH and a recording teardown hook. Each case sources
# task-end.sh in a subshell so the caller's CWD can be observed; prompt answers
# are fed on stdin. Touches no network and nothing outside its temp dir.

set -uo pipefail  # not -e: run every case and tally failures

_TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_BIN="$(cd "$_TEST_DIR/.." && pwd)"
_SCRIPT="$_BIN/task-end.sh"
[[ -f "$_SCRIPT" ]] || { echo "FAIL: script under test not found: $_SCRIPT" >&2; exit 1; }

_TMP="$(mktemp -d)"
trap 'rm -rf "$_TMP"' EXIT
_TMP="$(cd -P "$_TMP" && pwd -P)"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

# Stub gh: never touches the network; reports $FAKE_GH_MERGED merged PRs (default 0).
mkdir -p "$_TMP/stubbin"
cat > "$_TMP/stubbin/gh" <<'STUB'
#!/bin/bash
echo "${FAKE_GH_MERGED:-0}"
STUB
chmod +x "$_TMP/stubbin/gh"
export PATH="$_TMP/stubbin:$PATH"

mkdir -p "$_TMP/remotes"
for _n in alpha beta; do
  git init --quiet --initial-branch=main "$_TMP/seed-$_n"
  echo "$_n" > "$_TMP/seed-$_n/README.md"
  git -C "$_TMP/seed-$_n" add README.md
  git -C "$_TMP/seed-$_n" commit --quiet -m "init $_n"
  git clone --quiet --bare "$_TMP/seed-$_n" "$_TMP/remotes/$_n.git"
done

_FAILS=0
_PASSES=0
_ok()   { echo "PASS: $1"; _PASSES=$((_PASSES + 1)); }
_fail() { echo "FAIL: $1 — $2"; _FAILS=$((_FAILS + 1)); }
_check() { [[ "$2" -eq 0 ]] && _ok "$1" || _fail "$1" "${3:-}"; }

_CASE=0
_WS="" _TASK="" _HOOKLOG=""
# Fresh workspace with a two-repo task (alpha, beta) and a recording teardown hook.
_fresh() {
  _CASE=$((_CASE + 1))
  _WS="$_TMP/ws$_CASE"
  _HOOKLOG="$_TMP/hook$_CASE.log"
  mkdir -p "$_WS/.facto"
  printf '{"clone_url": "file://%s/remotes/{repo}.git"}\n' "$_TMP" > "$_WS/.facto/workspace.json"
  git clone --quiet --origin upstream "file://$_TMP/remotes/alpha.git" "$_WS/alpha"
  git clone --quiet --origin upstream "file://$_TMP/remotes/beta.git" "$_WS/beta"
  cat > "$_WS/.facto/worktree-teardown.sh" <<HOOK
#!/bin/bash
echo "event=\$FACTO_TASK_EVENT repos=\$(printf '%s' "\$FACTO_TASK_REPOS" | paste -sd, -) slug=\$FACTO_TASK_SLUG" >> "$_HOOKLOG"
HOOK
  (cd "$_WS" && source "$_BIN/task-start.sh" demo task --repo alpha --repo beta >/dev/null 2>&1)
  _TASK="$_WS/.facto/worktrees/UNKNOWN-demo-task"
}

_out="" _rc=0 _cwd_after=""
_run() { # <cwd> <stdin-answers>  — sources task-end.sh in a subshell
  local cwd="$1" answers="$2"
  _out="$(cd "$cwd" && source "$_SCRIPT" <<<"$answers" 2>&1; _r=$?; echo "__CWD__$(pwd -P)"; exit $_r)"; _rc=$?
  _cwd_after="${_out##*__CWD__}"
  _out="${_out%__CWD__*}"
}

_gone() { [[ ! -e "$_TASK" && ! -e "$_TASK/alpha" && ! -e "$_TASK/beta" ]]; }
_wt_count() { git -C "$_WS/$1" worktree list --porcelain | grep -c '^worktree '; }

# --- clean two-repo task: everything removed ---
_fresh
mkdir -p "$_TASK/planning"; echo doc > "$_TASK/planning/x.md"
_run "$_TASK" ""
_check "clean: exits 0" "$_rc" "rc=$_rc out=$_out"
_gone; _check "clean: task directory and worktrees gone" $?
[[ "$(_wt_count alpha)" == 1 && "$(_wt_count beta)" == 1 ]]; _check "clean: worktrees unregistered in each repo" $?
[[ "$_cwd_after" == "$_WS" ]]; _check "clean: working directory at ws root" $? "cwd=$_cwd_after"
[[ "$(wc -l < "$_HOOKLOG")" == 1 ]]; _check "clean: teardown ran exactly once" $?
grep -q "event=end repos=alpha,beta slug=UNKNOWN-demo-task" "$_HOOKLOG"; _check "clean: teardown got FACTO_TASK_EVENT=end" $? "$(cat "$_HOOKLOG")"
grep -q "Planning docs" <<<"$_out"; _check "clean: planning-deleted message printed when planning/ existed" $?
! git -C "$_WS/alpha" show-ref --verify --quiet refs/heads/feat/UNKNOWN-demo-task; _check "clean: merged (no-commit) branch deleted" $?

# --- no planning dir: no planning message ---
_fresh
_run "$_TASK" ""
! grep -q "Planning docs" <<<"$_out"; _check "no planning/: message not printed" $?

# --- dirty repo, abort: nothing removed, no teardown ---
_fresh
echo dirty > "$_TASK/beta/new.txt"
_run "$_TASK" "a"
[[ "$_rc" -ne 0 ]]; _check "dirty+a: non-zero exit" $?
[[ -d "$_TASK/alpha" && -d "$_TASK/beta" && -f "$_TASK/beta/new.txt" ]]; _check "dirty+a: nothing removed" $?
[[ ! -e "$_HOOKLOG" ]]; _check "dirty+a: teardown not run" $?

# --- dirty repo, discard declined ---
_fresh
echo dirty > "$_TASK/beta/new.txt"
_run "$_TASK" $'d\nn'
[[ "$_rc" -ne 0 && -f "$_TASK/beta/new.txt" && -d "$_TASK/alpha" ]]; _check "dirty+d+n: nothing removed or discarded" $?

# --- dirty repo, discard confirmed ---
_fresh
echo dirty > "$_TASK/beta/new.txt"; echo changed >> "$_TASK/alpha/README.md"
_run "$_TASK" $'d\ny\nd\ny'
_check "dirty+d+y: exits 0" "$_rc" "rc=$_rc out=$_out"
_gone; _check "dirty+d+y: task removed" $?
[[ "$(git -C "$_WS/alpha" stash list | wc -l)" == 0 ]]; _check "never stashes" $?

# --- dirty in repo 2 only, abort in repo 2 leaves a clean repo 1 alone ---
_fresh
echo dirty > "$_TASK/beta/new.txt"
_run "$_TASK" $'x'
[[ -d "$_TASK/alpha" && -d "$_TASK/beta" ]]; _check "dirty+bad answer: aborts, nothing removed" $?

# --- commit option ---
_fresh
echo dirty > "$_TASK/beta/new.txt"
_run "$_TASK" $'c\nsave work\ny'
_gone; _check "dirty+c: task removed after commit" $?
[[ "$(git -C "$_WS/beta" log -1 --format=%s feat/UNKNOWN-demo-task 2>/dev/null)" == "save work" ]]; _check "dirty+c: work committed and branch kept" $?

# --- commit ahead, no origin: prompts to continue without pushing ---
_fresh
echo more > "$_TASK/alpha/more.txt"
git -C "$_TASK/alpha" add more.txt; git -C "$_TASK/alpha" commit --quiet -m "ahead"
_run "$_TASK" "n"
grep -q "no 'origin' remote" <<<"$_out"; _check "no origin: reports no origin" $? "$_out"
grep -q "Continue without pushing" <<<"$_out" || grep -q "alpha" <<<"$_out"; _check "no origin: lists repo" $?
[[ "$_rc" -ne 0 && -d "$_TASK/alpha" && -d "$_TASK/beta" && ! -e "$_HOOKLOG" ]]; _check "no origin + n: nothing removed" $?
_run "$_TASK" "y"
_check "no origin + y: exits 0" "$_rc" "rc=$_rc out=$_out"
_gone; _check "no origin + y: task removed" $?
git -C "$_WS/alpha" show-ref --verify --quiet refs/heads/feat/UNKNOWN-demo-task; _check "no origin + y: unmerged branch kept" $?
grep -q "kept (not yet merged)" <<<"$_out"; _check "no origin + y: reports kept branch" $?
git -C "$_WS/alpha" remote get-url origin >/dev/null 2>&1; [[ $? -ne 0 ]]; _check "never forks / adds origin" $?

# --- commit ahead, origin present: push on yes ---
_fresh
git -C "$_WS/alpha" remote add origin "file://$_TMP/remotes/alpha.git"
echo more > "$_TASK/alpha/more.txt"
git -C "$_TASK/alpha" add more.txt; git -C "$_TASK/alpha" commit --quiet -m "ahead"
_run "$_TASK" "y"
_check "origin + Y: exits 0" "$_rc" "rc=$_rc out=$_out"
git --git-dir="$_TMP/remotes/alpha.git" show-ref --verify --quiet refs/heads/feat/UNKNOWN-demo-task; _check "origin + Y: branch pushed" $?
git --git-dir="$_TMP/remotes/alpha.git" update-ref -d refs/heads/feat/UNKNOWN-demo-task

# --- origin present, answer n: no push, still removed ---
_fresh
git -C "$_WS/alpha" remote add origin "file://$_TMP/remotes/alpha.git"
echo more > "$_TASK/alpha/more.txt"
git -C "$_TASK/alpha" add more.txt; git -C "$_TASK/alpha" commit --quiet -m "ahead"
_run "$_TASK" "n"
! git --git-dir="$_TMP/remotes/alpha.git" show-ref --verify --quiet refs/heads/feat/UNKNOWN-demo-task; _check "origin + n: nothing pushed" $?
_gone; _check "origin + n: task removed" $?

# --- origin present, no input at all: never push, remove nothing ---
# The push prompt defaults to yes, so end of input must not count as an empty
# answer: run with stdin from /dev/null, as a script or a careless test would.
_fresh
git -C "$_WS/alpha" remote add origin "file://$_TMP/remotes/alpha.git"
echo more > "$_TASK/alpha/more.txt"
git -C "$_TASK/alpha" add more.txt; git -C "$_TASK/alpha" commit --quiet -m "ahead"
_out="$(cd "$_TASK" && source "$_SCRIPT" </dev/null 2>&1)"; _rc=$?
[[ "$_rc" -ne 0 ]]; _check "origin + EOF: non-zero exit" $? "rc=$_rc out=$_out"
! git --git-dir="$_TMP/remotes/alpha.git" show-ref --verify --quiet refs/heads/feat/UNKNOWN-demo-task; _check "origin + EOF: nothing pushed" $? "$_out"
[[ -d "$_TASK/alpha" && -d "$_TASK/beta" && ! -e "$_HOOKLOG" ]]; _check "origin + EOF: nothing removed, teardown not run" $? "$_out"
grep -q "end of input" <<<"$_out"; _check "origin + EOF: says why it aborted" $? "$_out"

# --- dirty repo, no input at all: abort before anything else ---
_fresh
echo dirty > "$_TASK/alpha/dirty.txt"
_out="$(cd "$_TASK" && source "$_SCRIPT" </dev/null 2>&1)"; _rc=$?
[[ "$_rc" -ne 0 && -f "$_TASK/alpha/dirty.txt" && -d "$_TASK/beta" ]]; _check "dirty + EOF: aborts, nothing discarded or removed" $? "rc=$_rc out=$_out"

# --- run from inside a member worktree ---
_fresh
mkdir -p "$_TASK/planning"
_run "$_TASK/alpha" ""
_check "member: exits 0" "$_rc" "rc=$_rc out=$_out"
_gone; _check "member: task removed same as from task dir" $?
[[ "$_cwd_after" == "$_WS" ]]; _check "member: working directory at ws root" $? "cwd=$_cwd_after"

# --- a failing worktree removal leaves the task directory ---
_fresh
git -C "$_WS/beta" worktree lock "$_TASK/beta"
_run "$_TASK" ""
[[ "$_rc" -ne 0 && -d "$_TASK" && -f "$_TASK/task.json" ]]; _check "remove failure: task directory kept, non-zero exit" $? "rc=$_rc"
grep -q "left in place" <<<"$_out"; _check "remove failure: reported" $?
git -C "$_WS/beta" worktree unlock "$_TASK/beta"

# --- gh reports a merged PR, but the branch has commits on no remote: kept ---
# gh matches --head by branch name only, so a same-named PR merged by someone
# else must not get local-only work deleted.
_fresh
echo more > "$_TASK/alpha/more.txt"
git -C "$_TASK/alpha" add more.txt; git -C "$_TASK/alpha" commit --quiet -m "local only"
export FAKE_GH_MERGED=1
_run "$_TASK" "y"
unset FAKE_GH_MERGED
_check "gh merged + local-only commits: exits 0" "$_rc" "rc=$_rc out=$_out"
git -C "$_WS/alpha" show-ref --verify --quiet refs/heads/feat/UNKNOWN-demo-task; _check "gh merged + local-only commits: branch kept" $? "$_out"

# --- gh reports a merged PR and the branch is fully pushed: deleted ---
_fresh
git -C "$_WS/alpha" remote add origin "file://$_TMP/remotes/alpha.git"
echo more > "$_TASK/alpha/more.txt"
git -C "$_TASK/alpha" add more.txt; git -C "$_TASK/alpha" commit --quiet -m "pushed"
git -C "$_TASK/alpha" push --quiet origin feat/UNKNOWN-demo-task
export FAKE_GH_MERGED=1
_run "$_TASK" ""
unset FAKE_GH_MERGED
_check "gh merged + pushed: exits 0" "$_rc" "rc=$_rc out=$_out"
! git -C "$_WS/alpha" show-ref --verify --quiet refs/heads/feat/UNKNOWN-demo-task; _check "gh merged + pushed: branch deleted" $? "$_out"
git --git-dir="$_TMP/remotes/alpha.git" update-ref -d refs/heads/feat/UNKNOWN-demo-task

# --- detached HEAD in a member: the task branch from task.json is used ---
_fresh
git -C "$_TASK/alpha" checkout --quiet --detach
_run "$_TASK" ""
_check "detached: exits 0" "$_rc" "rc=$_rc out=$_out"
! grep -q "branch HEAD" <<<"$_out"; _check "detached: never treats HEAD as the branch" $? "$_out"
grep -q "detached HEAD" <<<"$_out"; _check "detached: warns" $? "$_out"
! git -C "$_WS/alpha" show-ref --verify --quiet refs/heads/feat/UNKNOWN-demo-task; _check "detached: merged task branch deleted" $? "$_out"

# --- detached HEAD with commits on no branch: abort, remove nothing ---
_fresh
git -C "$_TASK/alpha" checkout --quiet --detach
echo d > "$_TASK/alpha/d.txt"
git -C "$_TASK/alpha" add d.txt; git -C "$_TASK/alpha" commit --quiet -m "detached work"
_run "$_TASK" "y"
[[ "$_rc" -ne 0 && -d "$_TASK/alpha" && -d "$_TASK/beta" && ! -e "$_HOOKLOG" ]]; _check "detached + orphan commits: aborts, nothing removed" $? "rc=$_rc out=$_out"
grep -q "on no branch" <<<"$_out"; _check "detached + orphan commits: says why" $? "$_out"

# --- detached worktree of a repo with no task branch, no new commits: ends ---
_fresh
git clone --quiet --origin upstream "file://$_TMP/remotes/alpha.git" "$_WS/gamma"
git -C "$_WS/gamma" worktree add --quiet --detach "$_TASK/gamma" upstream/main
_run "$_TASK" ""
_check "detached, no task branch, no commits: exits 0" "$_rc" "rc=$_rc out=$_out"
_gone; _check "detached, no task branch, no commits: task removed" $?

# --- a single-repo worktree inside a member repo still ends the single-repo way ---
_fresh
git -C "$_WS/alpha" worktree add --quiet -b old-task "$_WS/alpha/.facto/worktrees/old-task"
_run "$_WS/alpha/.facto/worktrees/old-task" "n"
! grep -q "not inside a workspace task" <<<"$_out"; _check "legacy worktree: not routed to the workspace flow" $? "$_out"
[[ ! -e "$_WS/alpha/.facto/worktrees/old-task" ]]; _check "legacy worktree: removed" $? "rc=$_rc out=$_out"
[[ -d "$_TASK/alpha" ]]; _check "legacy worktree: workspace task untouched" $?

# --- outside a task ---
_fresh
_run "$_WS" ""
[[ "$_rc" -ne 0 && -d "$_TASK" ]]; _check "ws root (not in a task): errors, removes nothing" $?

echo ""
echo "$_PASSES passed, $_FAILS failed"
[[ "$_FAILS" -eq 0 ]]
