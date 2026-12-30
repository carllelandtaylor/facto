#!/bin/bash
# task-cd.test.sh — tests for bin/task-cd.sh (sourced; picks a task dir and cds)
#
# Keys are piped on stdin; the list is drawn on stderr. Each case sources the
# script in a subshell and reports the directory it ended in.

set -uo pipefail

_TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_SCRIPT="${_TEST_DIR}/../task-cd.sh"
_TMP="$(mktemp -d)"
trap 'rm -rf "$_TMP"' EXIT
_TMP="$(cd "$_TMP" && pwd -P)"

_FAILS=0
_ok() { echo "PASS: $1"; }
_fail() { echo "FAIL: $1 — $2"; _FAILS=$((_FAILS + 1)); }
_check() { [[ "$2" -eq 0 ]] && _ok "$1" || _fail "$1" "${3:-}"; }

_out="" _rc=0 _end=""
_run() { # <cwd> <keys> [args...]  — sources task-cd.sh; _end is the final pwd
  local cwd="$1" keys="$2"; shift 2
  _out="$(cd "$cwd" && printf '%b' "$keys" | { source "$_SCRIPT" "$@" 2>&1; _r=$?; echo "__END__$(pwd -P)"; exit $_r; })"; _rc=$?
  _end="${_out##*__END__}"
  _out="${_out%__END__*}"
}

# --- Single repo: main checkout + two task worktrees ---
_R="$_TMP/repo"
git init --quiet --initial-branch=main "$_R"
git -C "$_R" -c user.email=t@e -c user.name=t commit --quiet --allow-empty -m init
git -C "$_R" worktree add --quiet -b feat/1-alpha "$_R/.facto/worktrees/1-alpha"
git -C "$_R" worktree add --quiet -b feat/2-beta "$_R/.facto/worktrees/2-beta"
_A="$_R/.facto/worktrees/1-alpha"
_B="$_R/.facto/worktrees/2-beta"

_run "$_R" '\n'
[[ "$_rc" -eq 0 && "$_end" == "$_R" ]]; _check "repo: Enter at once stays on the current entry (main checkout)" $? "rc=$_rc end=$_end"
[[ "$_out" == *"(main checkout)"* && "$_out" == *"1-alpha"*"feat/1-alpha"* && "$_out" == *"2-beta"* ]]; _check "repo: lists main checkout and both worktrees with branches" $? "$_out"

_run "$_R" '\033[B\n'
[[ "$_rc" -eq 0 && "$_end" == "$_A" ]]; _check "repo: Down + Enter goes to the next entry" $? "rc=$_rc end=$_end"

_run "$_R" '\033[B\033[B\033[B\033[B\n'
[[ "$_end" == "$_B" ]]; _check "repo: Down past the end stops on the last entry" $? "end=$_end"

_run "$_B" '\033[A\n'
[[ "$_end" == "$_A" ]]; _check "repo: starts on the current task; Up goes back one" $? "end=$_end"

mkdir -p "$_B/deep/er"
_run "$_B/deep/er" 'k\n'
[[ "$_end" == "$_A" ]]; _check "repo: from a subdirectory starts on its task; k moves up" $? "end=$_end"

_run "$_R" 'jj\n'
[[ "$_end" == "$_B" ]]; _check "repo: j moves down" $? "end=$_end"

_run "$_A" 'q'
[[ "$_rc" -ne 0 && "$_end" == "$_A" && "$_out" == *"Cancelled"* ]]; _check "repo: q cancels and stays put" $? "rc=$_rc end=$_end"

_run "$_A" '\033'
[[ "$_rc" -ne 0 && "$_end" == "$_A" ]]; _check "repo: Esc cancels" $? "rc=$_rc end=$_end"

_run "$_A" ''
[[ "$_rc" -ne 0 && "$_end" == "$_A" ]]; _check "repo: end of input cancels" $? "rc=$_rc end=$_end"

_run "$_R" '' beta
[[ "$_rc" -eq 0 && "$_end" == "$_B" ]]; _check "repo: name argument cds straight there" $? "rc=$_rc end=$_end out=$_out"

_run "$_R" '' 1-
[[ "$_end" == "$_A" ]]; _check "repo: name argument matches part of a name" $? "end=$_end"

_run "$_R" '' nope
[[ "$_rc" -ne 0 && "$_end" == "$_R" && "$_out" == *"no task matches"* ]]; _check "repo: unknown name fails and stays put" $? "rc=$_rc out=$_out"

_run "$_R" '' a
[[ "$_rc" -ne 0 && "$_out" == *"more than one task matches"* ]]; _check "repo: ambiguous name fails" $? "rc=$_rc out=$_out"

# --- Multi-repo workspace: root + two tasks ---
_WS="$_TMP/ws"
mkdir -p "$_WS/.facto/worktrees/trunk-1_bed-2" "$_WS/.facto/worktrees/fm2-3"
echo '{"clone_url":"https://example.invalid/{repo}.git"}' > "$_WS/.facto/workspace.json"
echo '{"slug":"trunk-1_bed-2","branch":"feat/trunk-1_bed-2","index":0}' > "$_WS/.facto/worktrees/trunk-1_bed-2/task.json"
echo '{"slug":"fm2-3","branch":"feat/fm2-3","index":1}' > "$_WS/.facto/worktrees/fm2-3/task.json"
mkdir -p "$_WS/.facto/worktrees/not-a-task"

_run "$_WS" '\033[B\n'
[[ "$_rc" -eq 0 && "$_end" == "$_WS/.facto/worktrees/fm2-3" ]]; _check "workspace: root first, then tasks; Down + Enter" $? "rc=$_rc end=$_end out=$_out"
[[ "$_out" == *"(workspace root)"* && "$_out" == *"trunk-1_bed-2"*"feat/trunk-1_bed-2"* && "$_out" != *"not-a-task"* ]]; _check "workspace: lists root and tasks with branches, skips dirs without task.json" $? "$_out"

_run "$_WS/.facto/worktrees/fm2-3" '\033[A\033[A\n'
[[ "$_end" == "$_WS" ]]; _check "workspace: from a task, Up twice goes to the root" $? "end=$_end"

_run "$_WS" '' trunk
[[ "$_end" == "$_WS/.facto/worktrees/trunk-1_bed-2" ]]; _check "workspace: name argument" $? "end=$_end"

# --- Long lines are cut to the terminal width, never wrapped ---
_LONG="$_R/.facto/worktrees/3-a-very-long-task-name-that-would-wrap-on-a-narrow-terminal"
git -C "$_R" worktree add --quiet -b feat/3-a-very-long-task-name-that-would-wrap-on-a-narrow-terminal "$_LONG"
_out="$(cd "$_R" && printf '\033[B\033[B\033[B\n' | COLUMNS=40 bash -c 's="$1"; shift; source "$s" 2>&1; echo "__END__$(pwd -P)"' _ "$_SCRIPT")"
_end="${_out##*__END__}"
_widest="$(printf '%s' "${_out%__END__*}" | sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' | grep -v '^Now in:' | LC_ALL=C.UTF-8 bash -c 'm=0; while IFS= read -r l; do [[ ${#l} -le $m ]] || m=${#l}; done; echo $m')"
[[ "$_widest" -le 39 ]]; _check "long names: every drawn line fits in 40 columns (widest $_widest)" $? "${_out%__END__*}"
[[ "$_out" == *"…"* ]]; _check "long names: cut lines end in …" $?
[[ "$_end" == "$_LONG" ]]; _check "long names: the cut entry can still be picked" $? "end=$_end"
git -C "$_R" worktree remove "$_LONG"

# --- Nowhere to go ---
mkdir -p "$_TMP/plain"
_run "$_TMP/plain" '\n'
[[ "$_rc" -ne 0 && "$_out" == *"not inside a git repository or a Facto workspace"* ]]; _check "outside a repo: fails with message" $? "rc=$_rc out=$_out"

_R2="$_TMP/lonely"
git init --quiet "$_R2"
_run "$_R2" '\n'
[[ "$_rc" -ne 0 && "$_out" == *"No tasks"* ]]; _check "repo with no worktrees: says there are no tasks" $? "rc=$_rc out=$_out"

# --- Leaves no variables behind ---
_leak="$(cd "$_R" && printf '\n' | { source "$_SCRIPT" >/dev/null 2>&1; compgen -v | grep '^_tcd_'; declare -F | grep -c ' _tcd_'; })"
[[ "$_leak" == "0" ]]; _check "cleans up its variables and functions" $? "left: $_leak"

echo ""
if [[ "$_FAILS" -eq 0 ]]; then echo "ALL PASS"; exit 0; else echo "$_FAILS test(s) FAILED"; exit 1; fi
