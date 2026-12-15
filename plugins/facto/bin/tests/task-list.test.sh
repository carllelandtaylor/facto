#!/bin/bash
# task-list.test.sh — snapshot test for bin/task-list.sh
#
# Sets up a throwaway git repo with two fake worktree directories
# (added in reverse alphabetical order to prove the sort), sources
# task-list.sh, and diffs stdout against an expected snapshot.

set -eo pipefail

# --- Resolve the script under test relative to this file's location ---
_TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_SCRIPT_UNDER_TEST="${_TEST_DIR}/../task-list.sh"

if [[ ! -f "$_SCRIPT_UNDER_TEST" ]]; then
  echo "FAIL: script under test not found: $_SCRIPT_UNDER_TEST" >&2
  exit 1
fi

# --- Set up a throwaway repo with two fake worktrees ---
_TMP="$(mktemp -d)"
_DIFF="$(mktemp)"
trap 'rm -rf "$_TMP" "$_DIFF"' EXIT

cd "$_TMP"
git init --quiet --initial-branch=main
git config user.email "test@example.com"
git config user.name  "test"
echo "init" > README.md
git add README.md
git commit --quiet -m "init"

mkdir -p "$_TMP/.facto/worktrees"

# Add in reverse alphabetical order so the sort test is meaningful.
git worktree add --quiet -b feat/zebra-task "$_TMP/.facto/worktrees/zebra-task" main
git worktree add --quiet -b feat/alpha-task "$_TMP/.facto/worktrees/alpha-task" main

# --- Source task-list.sh from inside one of the worktrees and capture stdout ---
cd "$_TMP/.facto/worktrees/zebra-task"
ACTUAL="$(source "$_SCRIPT_UNDER_TEST")"

# --- Expected snapshot (interpolate the temp dir so paths match) ---
EXPECTED="Name: alpha-task
  Path: ${_TMP}/.facto/worktrees/alpha-task
  Branch: feat/alpha-task

Name: zebra-task
  Path: ${_TMP}/.facto/worktrees/zebra-task
  Branch: feat/zebra-task
"

# --- Diff and report ---
if ! diff -u <(printf '%s' "$EXPECTED") <(printf '%s\n' "$ACTUAL") > "$_DIFF" 2>&1; then
  echo "FAIL: task-list output did not match expected snapshot" >&2
  echo "--- diff (expected vs actual) ---" >&2
  cat "$_DIFF" >&2
  exit 1
fi

echo "PASS: task-list snapshot matches expected output"

# ==========================================================================
# Workspace mode: a multi-repo workspace lists task directories, not worktrees
# of one repo. Two tasks: "one-task" holds two repos, "two-task" holds none.
# ==========================================================================

_WSTMP="$(cd -P "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$_TMP" "$_DIFF" "$_WSTMP"' EXIT
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

_WS="$_WSTMP/ws"
mkdir -p "$_WS/.facto/worktrees/two-task" "$_WS/.facto/worktrees/one-task"
echo '{}' > "$_WS/.facto/workspace.json"
for _r in alpha beta; do
  git init --quiet --initial-branch=main "$_WS/$_r"
  echo "$_r" > "$_WS/$_r/README.md"
  git -C "$_WS/$_r" add README.md
  git -C "$_WS/$_r" commit --quiet -m "init"
  git -C "$_WS/$_r" worktree add --quiet -b feat/one "$_WS/.facto/worktrees/one-task/$_r" main
done
mkdir -p "$_WS/.facto/worktrees/one-task/planning"
printf '{"slug":"one-task","branch":"feat/one","index":0}\n' > "$_WS/.facto/worktrees/one-task/task.json"
printf '{"slug":"two-task","branch":"feat/two","index":1}\n' > "$_WS/.facto/worktrees/two-task/task.json"

WS_EXPECTED="Name: one-task
  Path: ${_WS}/.facto/worktrees/one-task
  Branch: feat/one
  Repos: alpha, beta

Name: two-task
  Path: ${_WS}/.facto/worktrees/two-task
  Branch: feat/two
  Repos: (none)
"

_ws_check() { # <label> <cwd>
  cd "$2"
  _ws_actual="$(source "$_SCRIPT_UNDER_TEST")"
  if ! diff -u <(printf '%s' "$WS_EXPECTED") <(printf '%s\n' "$_ws_actual") > "$_DIFF" 2>&1; then
    echo "FAIL: $1" >&2
    cat "$_DIFF" >&2
    exit 1
  fi
  echo "PASS: $1"
}

_ws_check "workspace: listed from the workspace root" "$_WS"
_ws_check "workspace: listed from inside a member worktree" "$_WS/.facto/worktrees/one-task/alpha"
_ws_check "workspace: listed from a member's main checkout" "$_WS/alpha"

# A single-repo worktree made inside a member repo before the workspace existed
# keeps the single-repo listing.
git -C "$_WS/alpha" worktree add --quiet -b old-task "$_WS/alpha/.facto/worktrees/old-task" main
cd "$_WS/alpha/.facto/worktrees/old-task"
_ws_legacy="$(source "$_SCRIPT_UNDER_TEST")"
if ! grep -q "Name: old-task" <<<"$_ws_legacy" || grep -q "Name: one-task" <<<"$_ws_legacy"; then
  echo "FAIL: workspace: a legacy single-repo worktree should list its repo's worktrees, got: $_ws_legacy" >&2
  exit 1
fi
echo "PASS: workspace: legacy single-repo worktree keeps the single-repo listing"
git -C "$_WS/alpha" worktree remove --force "$_WS/alpha/.facto/worktrees/old-task"

# No tasks at all.
rm -rf "$_WS/.facto/worktrees/one-task" "$_WS/.facto/worktrees/two-task"
cd "$_WS"
_ws_none="$(source "$_SCRIPT_UNDER_TEST")"
if [[ "$_ws_none" != "No active tasks." ]]; then
  echo "FAIL: workspace: expected 'No active tasks.', got: $_ws_none" >&2
  exit 1
fi
echo "PASS: workspace: no tasks"
