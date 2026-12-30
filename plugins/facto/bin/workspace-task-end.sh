#!/bin/bash
# workspace-task-end.sh — End a workspace task (multi-repo): check every repo,
# run the workspace teardown hook once, remove every worktree and the task dir.
# Must be SOURCED, normally by task-end.sh when a workspace is detected, so it
# can change the caller's CWD.
#
# Usage: source workspace-task-end.sh
#
# Run from the task directory or from one of its member worktrees. Nothing is
# removed until every repo has passed the uncommitted-changes and unpushed-commits
# checks. There is deliberately no stash option: the stash stack is shared with
# every other worktree of the repo. Planning docs live in the task directory and
# are deleted with it.

_wte_helper="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/facto-helper.sh"

_wte_cleanup() {
  unset _wte_helper _wte_ws _wte_task_dir _wte_slug _wte_repos _wte_repo _wte_name _wte_status
  unset _wte_choice _wte_msg _wte_confirm _wte_plan _wte_rc _wte_action _wte_cmd
  unset _wte_push_repos _wte_push_cmds _wte_nopush_repos _wte_ahead _wte_base _wte_ans _wte_i
  unset _wte_main _wte_branch _wte_merged _wte_count _wte_hook _wte_remove_failed _wte_names
  unset _wte_had_planning _wte_index _wte_branches _wte_mains _wte_bases _wte_dirty
  unset _wte_task_branch _wte_onlylocal
  unset -f _wte_cleanup _wte_ask _wte_repo_branch
}

# Prompt and read one answer into the variable named $2. End of input (stdin
# closed or redirected from /dev/null) is never taken as an answer: a default
# such as the [Y/n] on the push prompt would otherwise turn "no input" into
# "yes" and push. On end of input this fails, and every caller aborts.
_wte_ask() {
  if read -r -p "$1" "$2" || [[ -n "${!2}" ]]; then
    return 0
  fi
  echo ""
  echo "No answer (end of input). Aborted. Nothing was removed."
  return 1
}

# The branch a member worktree is on. A detached HEAD falls back to the task's
# branch from task.json, so the task branch is still checked and cleaned up.
_wte_repo_branch() {
  local b
  b="$(git -C "$1" rev-parse --abbrev-ref HEAD 2>/dev/null)"
  if [[ "$b" == "HEAD" || -z "$b" ]]; then
    echo "Warning: $(basename "$1") has a detached HEAD; using the task branch ${_wte_task_branch:-(unknown)}." >&2
    b="$_wte_task_branch"
  fi
  printf '%s\n' "$b"
}

if ! _wte_ws="$("$_wte_helper" workspace-root 2>/dev/null)"; then
  echo "Error: not inside a Facto workspace."
  _wte_cleanup; return 1
fi
if ! _wte_task_dir="$("$_wte_helper" task-root 2>/dev/null)"; then
  echo "Error: not inside a workspace task. Run this from a task directory under $_wte_ws/.facto/worktrees/."
  _wte_cleanup; return 1
fi
_wte_slug="$(basename "$_wte_task_dir")"
_wte_task_branch="$(jq -r '.branch // empty' "$_wte_task_dir/task.json" 2>/dev/null)"

# Refuse anything that is not exactly <ws>/.facto/worktrees/<slug>; the task
# directory is deleted with rm -rf below.
if [[ -z "$_wte_ws" || -z "$_wte_slug" || "$_wte_task_dir" != "$_wte_ws/.facto/worktrees/$_wte_slug" ]]; then
  echo "Error: unexpected task directory '$_wte_task_dir'; expected <workspace>/.facto/worktrees/<slug>. Nothing was removed."
  _wte_cleanup; return 1
fi

_wte_repos=()
while IFS= read -r _wte_repo; do
  [[ -n "$_wte_repo" ]] && _wte_repos+=("$_wte_repo")
done < <("$_wte_helper" --root "$_wte_task_dir" task-repos 2>/dev/null)

# --- Uncommitted changes, per repo ---

for _wte_repo in "${_wte_repos[@]}"; do
  _wte_name="$(basename "$_wte_repo")"
  _wte_status="$(git -C "$_wte_repo" status --short)"
  [[ -n "$_wte_status" ]] || continue
  echo "You have uncommitted changes in ${_wte_name}:"
  echo "$_wte_status"
  echo ""
  echo "What would you like to do?"
  echo "  [c] Commit them now"
  echo "  [d] Discard them"
  echo "  [a] Abort task-end"
  _wte_ask "Choice [c/d/a]: " _wte_choice || { _wte_cleanup; return 1; }
  case "$_wte_choice" in
    c|C)
      _wte_ask "Commit message: " _wte_msg || { _wte_cleanup; return 1; }
      if ! { git -C "$_wte_repo" add -A && git -C "$_wte_repo" commit -m "$_wte_msg"; }; then
        echo "Error: commit failed in ${_wte_name}. Nothing was removed."
        _wte_cleanup; return 1
      fi
      ;;
    d|D)
      _wte_ask "Are you sure you want to discard all changes in ${_wte_name}? [y/N]: " _wte_confirm || { _wte_cleanup; return 1; }
      if [[ "$_wte_confirm" != "y" && "$_wte_confirm" != "Y" ]]; then
        echo "Aborted. Nothing was removed."
        _wte_cleanup; return 1
      fi
      git -C "$_wte_repo" checkout -- . && git -C "$_wte_repo" clean -fd
      ;;
    *)
      echo "Aborted. Nothing was removed."
      _wte_cleanup; return 1
      ;;
  esac
done

# --- Detached HEADs, per repo ---
# Commits made on a detached HEAD are on no branch, so pushing the task branch
# does not carry them and removing the worktree would orphan them.

for _wte_repo in "${_wte_repos[@]}"; do
  [[ "$(git -C "$_wte_repo" rev-parse --abbrev-ref HEAD 2>/dev/null)" == "HEAD" ]] || continue
  _wte_branch=""
  if [[ -n "$_wte_task_branch" ]] && git -C "$_wte_repo" rev-parse --verify --quiet "refs/heads/$_wte_task_branch" >/dev/null; then
    _wte_branch="refs/heads/$_wte_task_branch"
  fi
  _wte_ahead="$(git -C "$_wte_repo" rev-list --count HEAD --not ${_wte_branch:+"$_wte_branch"} --remotes 2>/dev/null)" || _wte_ahead=1
  if [[ "$_wte_ahead" != 0 ]]; then
    echo "Error: $(basename "$_wte_repo") has a detached HEAD with commits that are on no branch."
    echo "Check out a branch there (for example: git -C $_wte_repo switch -c <name>) and run task-end again. Nothing was removed."
    _wte_cleanup; return 1
  fi
done

# --- Unpushed commits, per repo ---
# push-plan keys on the remote branch, not on @{upstream} (see task-end.sh).
# A repo with no origin (never forked) cannot be pushed from here: never fork.

_wte_push_repos=()
_wte_push_cmds=()
_wte_nopush_repos=()
for _wte_repo in "${_wte_repos[@]}"; do
  _wte_branch="$(_wte_repo_branch "$_wte_repo")"
  if _wte_plan="$(cd "$_wte_repo" && "$_wte_helper" push-plan 2>/dev/null)"; then
    _wte_action="$(printf '%s\n' "$_wte_plan" | grep '^action=' | cut -d= -f2-)"
    _wte_cmd="$(printf '%s\n' "$_wte_plan" | grep '^command=' | cut -d= -f2-)"
    [[ "$_wte_action" == "nothing-to-push" ]] && continue
    [[ -n "$_wte_cmd" ]] || _wte_cmd="git push -u origin ${_wte_branch}"
    _wte_push_repos+=("$_wte_repo")
    _wte_push_cmds+=("$_wte_cmd")
  elif git -C "$_wte_repo" remote get-url origin >/dev/null 2>&1; then
    # origin exists but the plan failed (unreachable, detached HEAD): prompt
    # rather than silently drop commits.
    _wte_push_repos+=("$_wte_repo")
    _wte_push_cmds+=("git push -u origin ${_wte_branch}")
  else
    # No origin: only a problem if the branch has commits beyond its base.
    _wte_base="$(cd "$_wte_repo" && "$_wte_helper" base-ref 2>/dev/null)" || _wte_base=""
    if [[ -n "$_wte_base" ]]; then
      _wte_ahead="$(git -C "$_wte_repo" rev-list --count "${_wte_base}..HEAD" 2>/dev/null)" || _wte_ahead=1
    else
      _wte_ahead=1
    fi
    [[ "$_wte_ahead" -gt 0 ]] && _wte_nopush_repos+=("$_wte_repo")
  fi
done

if [[ ${#_wte_nopush_repos[@]} -gt 0 ]]; then
  echo ""
  echo "These repos have unpushed commits but no 'origin' remote (never forked), so they cannot be pushed from here:"
  for _wte_repo in "${_wte_nopush_repos[@]}"; do echo "  $(basename "$_wte_repo")"; done
  _wte_ask "Continue without pushing them? [y/N]: " _wte_ans || { _wte_cleanup; return 1; }
  if [[ "$_wte_ans" != "y" && "$_wte_ans" != "Y" ]]; then
    echo "Aborted. Nothing was removed."
    _wte_cleanup; return 1
  fi
fi

if [[ ${#_wte_push_repos[@]} -gt 0 ]]; then
  echo ""
  echo "You have unpushed commits in:"
  for _wte_repo in "${_wte_push_repos[@]}"; do echo "  $(basename "$_wte_repo")"; done
  _wte_ask "Push before cleaning up? [Y/n]: " _wte_ans || { _wte_cleanup; return 1; }
  if [[ "$_wte_ans" != "n" && "$_wte_ans" != "N" ]]; then
    for _wte_i in "${!_wte_push_repos[@]}"; do
      if ! (cd "${_wte_push_repos[$_wte_i]}" && eval "${_wte_push_cmds[$_wte_i]}"); then
        echo "Error: push failed in $(basename "${_wte_push_repos[$_wte_i]}"). Aborting cleanup; nothing was removed."
        _wte_cleanup; return 1
      fi
    done
  fi
fi

# --- All checks passed: capture per-repo facts, then tear down ---

_wte_names=()
_wte_mains=()
_wte_branches=()
_wte_bases=()
for _wte_repo in "${_wte_repos[@]}"; do
  _wte_names+=("$(basename "$_wte_repo")")
  _wte_mains+=("$(git -C "$_wte_repo" worktree list --porcelain | head -1 | sed 's/^worktree //')")
  _wte_branches+=("$(_wte_repo_branch "$_wte_repo" 2>/dev/null)")
  _wte_bases+=("$(cd "$_wte_repo" && "$_wte_helper" base-ref 2>/dev/null)")
done

_wte_had_planning=false
[[ -d "$_wte_task_dir/planning" ]] && _wte_had_planning=true
_wte_index="$(jq -r '.index // empty' "$_wte_task_dir/task.json" 2>/dev/null)"

# Leave the task directory before anything inside it is removed.
cd "$_wte_ws" || { echo "Error: could not cd to $_wte_ws. Nothing was removed."; _wte_cleanup; return 1; }

_wte_hook="$_wte_ws/.facto/worktree-teardown.sh"
if [[ -f "$_wte_hook" ]]; then
  echo "Running workspace worktree-teardown hook..."
  FACTO_TASK_DIR="$_wte_task_dir" \
  FACTO_TASK_SLUG="$_wte_slug" \
  FACTO_TASK_INDEX="$_wte_index" \
  FACTO_TASK_EVENT="end" \
  FACTO_TASK_REPOS="$(printf '%s\n' "${_wte_names[@]}")" \
  bash "$_wte_hook" "$_wte_task_dir" || echo "Warning: the teardown hook exited non-zero; continuing."
fi

_wte_remove_failed=false
for _wte_i in "${!_wte_repos[@]}"; do
  _wte_repo="${_wte_repos[$_wte_i]}"
  _wte_main="${_wte_mains[$_wte_i]}"
  _wte_branch="${_wte_branches[$_wte_i]}"
  _wte_base="${_wte_bases[$_wte_i]}"

  _wte_merged=false
  # A merged PR found by gh is trusted only when every commit on the branch is
  # also on some remote ref. gh matches --head by branch name alone, and in a
  # workspace it queries the upstream repo, so another contributor's merged PR
  # with the same branch name would otherwise get unpushed work deleted.
  _wte_onlylocal="$(git -C "$_wte_main" rev-list --count "$_wte_branch" --not --remotes 2>/dev/null)" || _wte_onlylocal=1
  if [[ -n "$_wte_base" ]] && git -C "$_wte_main" merge-base --is-ancestor "$_wte_branch" "$_wte_base" 2>/dev/null; then
    _wte_merged=true
  elif [[ "$_wte_onlylocal" == 0 ]] && command -v gh &>/dev/null; then
    _wte_count="$(cd "$_wte_main" && gh pr list --head "$_wte_branch" --state merged --json number --jq 'length' 2>/dev/null)"
    [[ "$_wte_count" =~ ^[0-9]+$ && "$_wte_count" -gt 0 ]] && _wte_merged=true
  fi

  if ! git -C "$_wte_main" worktree remove --force "$_wte_repo"; then
    echo "Error: failed to remove worktree ${_wte_repo}."
    _wte_remove_failed=true
    continue
  fi

  if [[ "$_wte_merged" == true ]]; then
    if git -C "$_wte_main" branch -D "$_wte_branch" >/dev/null 2>&1; then
      echo "${_wte_names[$_wte_i]}: deleted merged branch ${_wte_branch}"
    else
      echo "${_wte_names[$_wte_i]}: could not delete branch ${_wte_branch}; kept."
    fi
  else
    echo "${_wte_names[$_wte_i]}: branch ${_wte_branch} kept (not yet merged)."
  fi
done

if [[ "$_wte_remove_failed" == true ]]; then
  echo "Stopped before deleting the task directory; it was left in place: ${_wte_task_dir}"
  _wte_cleanup; return 1
fi

# Re-assert the exact shape immediately before the destructive step.
if [[ -z "$_wte_ws" || -z "$_wte_slug" || "$_wte_task_dir" != "$_wte_ws/.facto/worktrees/$_wte_slug" ]]; then
  echo "Error: refusing to delete unexpected path '$_wte_task_dir'."
  _wte_cleanup; return 1
fi
rm -rf "$_wte_task_dir"
if [[ "$_wte_had_planning" == true ]]; then
  echo "Planning docs in the task directory were deleted with it."
fi

echo ""
echo "Task ended. You are now in: $(pwd)"
echo ""

_wte_cleanup
return 0
