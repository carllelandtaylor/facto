#!/bin/bash
# workspace-task-list.sh — List active workspace tasks (multi-repo)
# Must be SOURCED, normally by task-list.sh when a workspace is detected.
#
# Usage: source workspace-task-list.sh
#
# Lists every <ws>/.facto/worktrees/*/task.json, sorted by directory name, with
# the task's branch (from task.json) and the repos it contains. A task with no
# repos yet prints "Repos: (none)".

_wtl_helper="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/facto-helper.sh"

_wtl_ws="$("$_wtl_helper" workspace-root 2>/dev/null)" || {
  echo "Error: not inside a multi-repo workspace."
  unset _wtl_helper _wtl_ws
  return 1
}

_wtl_found=0
for _wtl_json in "$_wtl_ws"/.facto/worktrees/*/task.json; do
  [[ -f "$_wtl_json" ]] || continue
  _wtl_found=1
  _wtl_dir="$(dirname "$_wtl_json")"
  _wtl_branch="$(jq -r '.branch // empty' "$_wtl_json" 2>/dev/null)"
  _wtl_names=""
  while IFS= read -r _wtl_repo; do
    [[ -n "$_wtl_repo" ]] || continue
    _wtl_names="${_wtl_names:+${_wtl_names}, }$(basename "$_wtl_repo")"
  done < <(cd "$_wtl_dir" && "$_wtl_helper" task-repos 2>/dev/null)
  echo "Name: $(basename "$_wtl_dir")"
  echo "  Path: $_wtl_dir"
  echo "  Branch: $_wtl_branch"
  echo "  Repos: ${_wtl_names:-(none)}"
  echo ""
done

[[ "$_wtl_found" == 1 ]] || echo "No active tasks."

unset _wtl_helper _wtl_ws _wtl_found _wtl_json _wtl_dir _wtl_branch _wtl_names _wtl_repo
return 0
