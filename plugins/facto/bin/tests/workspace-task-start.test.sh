#!/bin/bash
# workspace-task-start.test.sh — tests for the workspace branch of bin/task-start.sh
#
# Builds a fake workspace in a throwaway temp dir with file:// bare remotes and
# a recording setup hook. Each case sources task-start.sh in a subshell so the
# caller's CWD can be observed. Touches no network and nothing outside its temp dir.

set -uo pipefail  # not -e: run every case and tally failures

_TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_SCRIPT="${_TEST_DIR}/../task-start.sh"
[[ -f "$_SCRIPT" ]] || { echo "FAIL: script under test not found: $_SCRIPT" >&2; exit 1; }

_TMP="$(mktemp -d)"
trap 'rm -rf "$_TMP"' EXIT
_TMP="$(cd -P "$_TMP" && pwd -P)"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

_mkremote() { # <name>
  local seed="$_TMP/seed-$1"
  git init --quiet --initial-branch=main "$seed"
  echo "$1" > "$seed/README.md"
  git -C "$seed" add README.md
  git -C "$seed" commit --quiet -m "init $1"
  git clone --quiet --bare "$seed" "$_TMP/remotes/$1.git"
}
mkdir -p "$_TMP/remotes"
_mkremote alpha
_mkremote beta

_WS="$_TMP/ws"
mkdir -p "$_WS/.facto"
printf '{"clone_url": "file://%s/remotes/{repo}.git"}\n' "$_TMP" > "$_WS/.facto/workspace.json"
git clone --quiet --origin upstream "file://$_TMP/remotes/alpha.git" "$_WS/alpha"
_HOOKLOG="$_TMP/hook.log"

_FAILS=0
_PASSES=0
_ok()   { echo "PASS: $1"; _PASSES=$((_PASSES + 1)); }
_fail() { echo "FAIL: $1 — $2"; _FAILS=$((_FAILS + 1)); }
_check() { [[ "$2" -eq 0 ]] && _ok "$1" || _fail "$1" "${3:-}"; }

_out="" _rc=0 _cwd_after=""
_run() { # <cwd> args...  — sources task-start.sh in a subshell
  local cwd="$1"; shift
  _out="$(cd "$cwd" && source "$_SCRIPT" "$@" 2>&1; _r=$?; echo "__CWD__$(pwd -P)"; exit $_r)"; _rc=$?
  _cwd_after="${_out##*__CWD__}"
  _out="${_out%__CWD__*}"
}
_task() { echo "$_WS/.facto/worktrees/$1"; }

# --- from the ws root: directory, task.json index 0, no repos ---
_run "$_WS" try workspace
_check "root: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ -d "$(_task UNKNOWN-try-workspace)" ]]; _check "root: task directory created" $?
[[ "$(jq -r .index "$(_task UNKNOWN-try-workspace)/task.json")" == "0" ]]; _check "root: index 0" $?
[[ "$(jq -r .branch "$(_task UNKNOWN-try-workspace)/task.json")" == "feat/UNKNOWN-try-workspace" ]]; _check "root: branch in task.json" $?
[[ "$(jq -r .slug "$(_task UNKNOWN-try-workspace)/task.json")" == "UNKNOWN-try-workspace" ]]; _check "root: slug in task.json" $?
[[ -z "$(facto_repos=$("${_TEST_DIR}/../facto-helper.sh" --root "$(_task UNKNOWN-try-workspace)" task-repos); echo "$facto_repos")" ]]; _check "root: no repos" $?
[[ "$_cwd_after" == "$(_task UNKNOWN-try-workspace)" ]]; _check "root: caller cwd ends in task dir" $? "cwd=$_cwd_after"

# --- indexes: second gets 1; after removing the first, a third gets 0 ---
_run "$_WS" second thing
[[ "$(jq -r .index "$(_task UNKNOWN-second-thing)/task.json")" == "1" ]]; _check "second task gets index 1" $?
rm -rf "$(_task UNKNOWN-try-workspace)"
_run "$_WS" third thing
[[ "$(jq -r .index "$(_task UNKNOWN-third-thing)/task.json")" == "0" ]]; _check "third task reuses index 0" $?

# --- inside a member main checkout ---
_run "$_WS/alpha" fix from alpha
_check "member: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ "$(git -C "$(_task UNKNOWN-fix-from-alpha)/alpha" rev-parse --abbrev-ref HEAD)" == "fix/UNKNOWN-fix-from-alpha" ]]; _check "member: task contains that repo on the branch" $?
[[ "$_cwd_after" == "$(_task UNKNOWN-fix-from-alpha)" ]]; _check "member: cwd is the task dir" $? "cwd=$_cwd_after"

# --- inside another task's member worktree ---
_run "$(_task UNKNOWN-fix-from-alpha)/alpha" from a worktree
_check "member worktree: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ -e "$(_task UNKNOWN-from-a-worktree)/alpha/.git" ]]; _check "member worktree: repo added" $?

# --- --repo twice ---
_run "$_WS" two repos --repo alpha --repo beta
_check "--repo x2: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ -e "$(_task UNKNOWN-two-repos)/alpha/.git" && -e "$(_task UNKNOWN-two-repos)/beta/.git" ]]; _check "--repo x2: both added" $?

# --- --issues names the task after its keys, joined to the title with "_" ---
_run "$_WS" --issues TRUNK-6915 bed-44 visit validation
_check "--issues: exits 0" "$_rc" "rc=$_rc out=$_out"
_T="$(_task trunk-6915_bed-44_visit-validation)"
[[ -f "$_T/task.json" ]]; _check "--issues: slug is keys_keys_title" $? "out=$_out; have: $(ls "$_WS/.facto/worktrees")"
[[ "$(jq -r .branch "$_T/task.json")" == "feat/trunk-6915_bed-44_visit-validation" ]]; _check "--issues: branch" $? "$(cat "$_T/task.json")"
[[ "$(jq -c .issues "$_T/task.json")" == '["TRUNK-6915","BED-44"]' ]]; _check "--issues: task.json lists the keys, upper-cased" $? "$(cat "$_T/task.json")"
[[ "$(cd "$_T" && "${_TEST_DIR}/../facto-helper.sh" task-slug)" == "trunk-6915_bed-44_visit-validation" ]]; _check "--issues: task-slug keeps the slug (no UNKNOWN-)" $?
(cd "$_T" && "${_TEST_DIR}/../facto-helper.sh" current-issue >/dev/null 2>&1); [[ $? -ne 0 ]]; _check "--issue: current-issue still exits 1 (no tracker)" $?

# --- upper-case keys typed at the start of the title count as --issue ---
_run "$_WS" FM2-715 If-Match support
_check "title keys: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ -f "$(_task fm2-715_if-match-support)/task.json" ]]; _check "title keys: slug" $? "have: $(ls "$_WS/.facto/worktrees")"

# --- a key alone, and a GitHub number ---
_run "$_WS" --issue abc-1
[[ "$_rc" -eq 0 && -f "$(_task abc-1)/task.json" ]]; _check "key only: slug is the key" $? "rc=$_rc out=$_out"
[[ "$(cd "$(_task abc-1)" && "${_TEST_DIR}/../facto-helper.sh" task-slug)" == "abc-1" ]]; _check "key only: task-slug keeps it" $?
_run "$_WS" --issue 42 fix login
[[ "$_rc" -eq 0 && -f "$(_task 42_fix-login)/task.json" ]]; _check "number: slug 42_fix-login" $? "rc=$_rc out=$_out"
[[ "$(jq -r .branch "$(_task 42_fix-login)/task.json")" == "fix/42_fix-login" ]]; _check "number: prefix from the title" $?

# --- lower-case words are not keys; bad --issue values create nothing ---
_run "$_WS" covid-19 tracker
[[ -f "$(_task UNKNOWN-covid-19-tracker)/task.json" ]]; _check "lower-case word is not taken as a key" $? "have: $(ls "$_WS/.facto/worktrees")"
_before="$(ls "$_WS/.facto/worktrees")"
_run "$_WS" --issue not_a_key something
[[ "$_rc" -ne 0 && "$_out" == *"not 'not_a_key'"* ]]; _check "--issue bad value: fails with message" $? "rc=$_rc out=$_out"
_run "$_WS" --issue
[[ "$_rc" -ne 0 ]]; _check "--issue without value: fails" $?
_run "$_WS" --issue ABC-3 --issue ABC-4 two singles
[[ "$_rc" -ne 0 && "$_out" == *"--issues <KEY> <KEY>"* ]]; _check "--issue twice: fails, points at --issues" $? "rc=$_rc out=$_out"
_run "$_WS" --issues
[[ "$_rc" -ne 0 ]]; _check "--issues without value: fails" $?
_run "$_WS" --issues visit validation
[[ "$_rc" -ne 0 && "$_out" == *"not 'visit'"* ]]; _check "--issues with no key: fails" $? "out=$_out"
_run "$_WS" --issue ABC-2 --branch feat/x
[[ "$_rc" -ne 0 && "$_out" == *"mutually exclusive"* ]]; _check "--issue with --branch: fails" $? "out=$_out"
[[ "$(ls "$_WS/.facto/worktrees")" == "$_before" ]]; _check "--issue errors: create nothing" $?

# --- duplicate slug errors ---
_run "$_WS" third thing
[[ "$_rc" -ne 0 && "$_out" == *"already exists"* ]]; _check "duplicate slug errors" $? "rc=$_rc out=$_out"

# --- planning docs written before task-start are adopted ---
mkdir -p "$(_task UNKNOWN-planned-first)/planning"
echo plan > "$(_task UNKNOWN-planned-first)/planning/implementation-plan.md"
_run "$_WS" planned first
_check "planned first: exits 0" "$_rc" "rc=$_rc out=$_out"
[[ -f "$(_task UNKNOWN-planned-first)/task.json" && -f "$(_task UNKNOWN-planned-first)/planning/implementation-plan.md" ]]; _check "planned first: task created, planning docs kept" $?
mkdir -p "$(_task UNKNOWN-not-only-planning)/planning" "$(_task UNKNOWN-not-only-planning)/other"
_run "$_WS" not only planning
[[ "$_rc" -ne 0 && "$_out" == *"already exists"* ]]; _check "existing dir with more than planning/: errors" $? "rc=$_rc out=$_out"

# --- no arguments ---
_run "$_WS"
[[ "$_rc" -ne 0 ]]; _check "no args: fails" $?

# --- hook receives start ---
cat > "$_WS/.facto/worktree-setup.sh" <<HOOK
#!/bin/bash
echo "\$FACTO_TASK_EVENT|\$FACTO_TASK_SLUG|\$FACTO_TASK_INDEX|\$FACTO_TASK_DIR|\$1|\${FACTO_TASK_REPO:-}|[\$FACTO_TASK_REPOS]" >> "$_HOOKLOG"
HOOK
_run "$_WS" hooked task --repo beta
_check "hook: exits 0" "$_rc" "rc=$_rc out=$_out"
_first="$(head -n1 "$_HOOKLOG")"
_idx="$(jq -r .index "$(_task UNKNOWN-hooked-task)/task.json")"
[[ "$_first" == "start|UNKNOWN-hooked-task|$_idx|$(_task UNKNOWN-hooked-task)|$(_task UNKNOWN-hooked-task)||[]" ]]; _check "hook: first call is start with empty REPOS/REPO" $? "got=$_first"
[[ "$(sed -n 2p "$_HOOKLOG")" == add-repo\|* ]]; _check "hook: add-repo runs after start" $? "log=$(cat "$_HOOKLOG")"

# --- failing hook: red banner, return 1, task dir left, cwd in task ---
printf '#!/bin/bash\nexit 3\n' > "$_WS/.facto/worktree-setup.sh"
_run "$_WS" failing hook --repo alpha
[[ "$_rc" -ne 0 ]]; _check "failing hook: returns non-zero" $? "rc=$_rc"
[[ "$_out" == *"SETUP FAILED"* ]]; _check "failing hook: banner" $?
[[ -f "$(_task UNKNOWN-failing-hook)/task.json" ]]; _check "failing hook: task dir left in place" $?
[[ "$_cwd_after" == "$(_task UNKNOWN-failing-hook)" ]]; _check "failing hook: cwd in task dir" $?

# --- failing repo add: reported, still cd, return 1 ---
rm -f "$_WS/.facto/worktree-setup.sh"
_run "$_WS" bad repo --repo nonexistent-repo
[[ "$_rc" -ne 0 ]]; _check "add failure: returns non-zero" $? "rc=$_rc"
[[ "$_out" == *"could not add repo 'nonexistent-repo'"* ]]; _check "add failure: reported" $? "out=$_out"
[[ "$_cwd_after" == "$(_task UNKNOWN-bad-repo)" ]]; _check "add failure: cwd in task dir" $?

# --- variables are unset after a run ---
_leak="$(cd "$_WS" && source "$_SCRIPT" leak check >/dev/null 2>&1; compgen -v _wts_ || true)"
[[ -z "$_leak" ]]; _check "no _wts_ variables leak" $? "leaked=$_leak"

echo ""
echo "Results: $_PASSES passed, $_FAILS failed"
[[ "$_FAILS" -eq 0 ]]
