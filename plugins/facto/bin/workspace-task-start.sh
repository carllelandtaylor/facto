#!/bin/bash
# workspace-task-start.sh — Create a workspace task (multi-repo) and cd into it
# Must be SOURCED, normally by task-start.sh when a workspace is detected.
#
# Usage:
#   source workspace-task-start.sh [--issue <KEY> | --issues <KEY> <KEY>...] <description words...> [--repo <name>]...
#   source workspace-task-start.sh --branch <branch-name> [--repo <name>]...
#
# Creates <ws>/.facto/worktrees/<slug>/ with a task.json, runs the workspace
# setup hook (FACTO_TASK_EVENT=start), then adds each --repo and, when invoked
# inside a member repo (its main checkout or a worktree of it), that repo too.
#
# --issue <KEY> names the task after one issue key, e.g. TRUNK-6915, SIO-9 or
# 123. --issues takes every issue key that follows it, up to the first word
# that is not a key. Description words typed as upper-case keys at the start
# (TRUNK-6915 BED-44 visit validation) count the same. The keys are used for
# naming only: Facto does not read or update the issues of a workspace task.
# Parts of the slug are joined with "_", so the keys stay visible:
#   --issues TRUNK-6915 BED-44 visit validation
#     -> slug trunk-6915_bed-44_visit-validation
# With no key the slug is UNKNOWN-<description>, as in a single-repo task.

_wts_bin="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_wts_helper="$_wts_bin/facto-helper.sh"

_wts_cleanup() {
  unset _wts_bin _wts_helper _wts_args _wts_repos _wts_branch_input _wts_ws _wts_cwd
  unset _wts_tdir _wts_rest _wts_seg _wts_member _wts_description _wts_prefix _wts_title_slug
  unset _wts_slug _wts_branch _wts_task_dir _wts_index _wts_used _wts_f _wts_setup_failed
  unset _wts_add_failed _wts_repos_added _wts_r _wts_red _wts_reset _wts_hook _wts_i
  unset _wts_issues _wts_key _wts_keys_slug _wts_issue_flag _wts_key_re
  unset -f _wts_cleanup
}

# --- Parse arguments ---

_wts_args=()
_wts_repos=()
_wts_branch_input=""
_wts_issues=()
_wts_issue_flag=""
_wts_key_re='^([A-Za-z][A-Za-z0-9]*-[0-9]+|[0-9]+)$'
while [[ $# -gt 0 ]]; do
  case "$1" in
    --issue|--issues)
      if [[ -n "$_wts_issue_flag" ]]; then
        echo "Error: give the issues once: --issue <KEY> for one, --issues <KEY> <KEY>... for several."
        _wts_cleanup; return 1
      fi
      _wts_issue_flag="$1"
      if [[ ! "${2:-}" =~ $_wts_key_re ]]; then
        echo "Error: $1 needs an issue key such as TRUNK-6915, or a number${2:+, not '$2'}."
        _wts_cleanup; return 1
      fi
      _wts_issues+=("${2^^}")
      shift 2
      if [[ "$_wts_issue_flag" == "--issues" ]]; then
        while [[ $# -gt 0 && "$1" =~ $_wts_key_re ]]; do
          _wts_issues+=("${1^^}")
          shift
        done
      fi
      ;;
    --branch)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --branch requires a value (a branch name)."
        _wts_cleanup; return 1
      fi
      _wts_branch_input="$2"
      shift 2
      ;;
    --repo)
      if [[ -z "${2:-}" ]]; then
        echo "Error: --repo requires a value (a repo name)."
        _wts_cleanup; return 1
      fi
      _wts_repos+=("$2")
      shift 2
      ;;
    *)
      _wts_args+=("$1")
      shift
      ;;
  esac
done

# Upper-case issue keys typed at the start of the description count as --issue.
while [[ ${#_wts_args[@]} -gt 0 && "${_wts_args[0]}" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]]; do
  _wts_issues+=("${_wts_args[0]}")
  _wts_args=("${_wts_args[@]:1}")
done

if [[ -n "$_wts_branch_input" && ${#_wts_issues[@]} -gt 0 ]]; then
  echo "Error: --branch and --issue are mutually exclusive."
  _wts_cleanup; return 1
fi
if [[ -z "$_wts_branch_input" && ${#_wts_args[@]} -eq 0 && ${#_wts_issues[@]} -eq 0 ]]; then
  echo "Usage: source task-start.sh [--issue <KEY>]... <description...> [--repo <name>]..."
  echo "       source task-start.sh --branch <branch-name> [--repo <name>]..."
  _wts_cleanup; return 1
fi
if [[ -n "$_wts_branch_input" && ${#_wts_args[@]} -gt 0 ]]; then
  echo "Error: --branch cannot be combined with description words."
  _wts_cleanup; return 1
fi

if ! _wts_ws="$("$_wts_helper" workspace-root 2>/dev/null)"; then
  echo "Error: not inside a Facto workspace."
  _wts_cleanup; return 1
fi

# --- Which member repo (if any) was this invoked in? ---
# The first path segment below the workspace root names the repo when it is a
# git repo (not .facto). Inside an existing task's member worktree the repo is
# the segment below that task directory instead.

_wts_cwd="$(pwd -P)"
_wts_member=""
if [[ "$_wts_cwd" == "$_wts_ws"/* ]]; then
  _wts_rest="${_wts_cwd#"$_wts_ws"/}"
  _wts_seg="${_wts_rest%%/*}"
  if [[ "$_wts_seg" == ".facto" ]]; then
    if [[ "$_wts_rest" == .facto/worktrees/*/* ]]; then
      _wts_rest="${_wts_rest#.facto/worktrees/}"
      _wts_tdir="${_wts_rest%%/*}"
      _wts_rest="${_wts_rest#*/}"
      _wts_seg="${_wts_rest%%/*}"
      if [[ -n "$_wts_seg" && -e "$_wts_ws/.facto/worktrees/$_wts_tdir/$_wts_seg/.git" ]]; then
        _wts_member="$_wts_seg"
      fi
    fi
  elif [[ -n "$_wts_seg" && -e "$_wts_ws/$_wts_seg/.git" ]]; then
    _wts_member="$_wts_seg"
  fi
fi

# --- Slug and branch (same rules as task-start.sh) ---

if [[ -n "$_wts_branch_input" ]]; then
  _wts_branch="$_wts_branch_input"
  _wts_slug="UNKNOWN-${_wts_branch_input##*/}"
else
  _wts_description="${_wts_args[*]}"
  _wts_prefix="feat"
  case "${_wts_description,,}" in
    fix*|bug*|patch*) _wts_prefix="fix" ;;
    chore*|cleanup*|refactor*) _wts_prefix="chore" ;;
    doc*|docs*|readme*) _wts_prefix="docs" ;;
    test*|spec*) _wts_prefix="test" ;;
  esac
  _wts_title_slug="$(echo "$_wts_description" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9]/-/g' | sed 's/--*/-/g' | sed 's/^-//;s/-$//' | cut -c1-40 | sed 's/-$//')"
  if [[ ${#_wts_issues[@]} -gt 0 ]]; then
    _wts_keys_slug=""
    for _wts_key in "${_wts_issues[@]}"; do
      _wts_keys_slug+="${_wts_keys_slug:+_}${_wts_key,,}"
    done
    _wts_slug="${_wts_keys_slug}${_wts_title_slug:+_}${_wts_title_slug}"
  else
    _wts_slug="UNKNOWN-${_wts_title_slug}"
  fi
  _wts_branch="${_wts_prefix}/${_wts_slug}"
fi

# --- Preflight ---

_wts_task_dir="$_wts_ws/.facto/worktrees/$_wts_slug"
# A planning skill run at the workspace root before task-start (task-dir <slug>)
# leaves a task directory holding only planning/ and no task.json: adopt it, so
# its docs become this task's. Anything else already there is refused.
if [[ -e "$_wts_task_dir" ]]; then
  _wts_f="$(find "$_wts_task_dir" -mindepth 1 -maxdepth 1 ! -name planning -print -quit 2>/dev/null)"
  if [[ ! -d "$_wts_task_dir" || -e "$_wts_task_dir/task.json" || -n "$_wts_f" ]]; then
    echo "Error: task directory already exists: $_wts_task_dir"
    _wts_cleanup; return 1
  fi
  echo "Using the existing planning docs in $_wts_task_dir/planning"
fi

# --- Create the task ---

mkdir -p "$_wts_task_dir"

# Lowest non-negative integer not used by any other task in the workspace.
_wts_used=" "
for _wts_f in "$_wts_ws"/.facto/worktrees/*/task.json; do
  [[ -f "$_wts_f" ]] || continue
  _wts_used+="$(jq -r '.index // empty' "$_wts_f" 2>/dev/null) "
done
_wts_index=0
while [[ "$_wts_used" == *" $_wts_index "* ]]; do
  _wts_index=$((_wts_index + 1))
done

if ! jq -n \
    --arg slug "$_wts_slug" \
    --arg branch "$_wts_branch" \
    --argjson index "$_wts_index" \
    --arg started "$(date -Iseconds)" \
    --args \
    '{ slug: $slug, branch: $branch, index: $index, started_at: $started }
     + (if ($ARGS.positional | length) > 0 then { issues: $ARGS.positional } else {} end)' \
    "${_wts_issues[@]}" \
    > "$_wts_task_dir/task.json"; then
  echo "Error: could not write $_wts_task_dir/task.json"
  _wts_cleanup; return 1
fi

# --- Start hook ---
# A failing hook does not undo anything; the failure is repeated in red at the
# very end, where it cannot scroll away (same as task-start.sh).

_wts_setup_failed=0
_wts_hook="$_wts_ws/.facto/worktree-setup.sh"
if [[ -f "$_wts_hook" ]]; then
  echo "Running workspace worktree-setup hook..."
  if ! FACTO_TASK_DIR="$_wts_task_dir" \
       FACTO_TASK_SLUG="$_wts_slug" \
       FACTO_TASK_INDEX="$_wts_index" \
       FACTO_TASK_EVENT="start" \
       FACTO_TASK_REPOS="" \
       bash "$_wts_hook" "$_wts_task_dir"; then
    _wts_setup_failed=1
  fi
fi

# --- Add repos (not after a failed start hook: the task is not set up) ---

_wts_add_failed=0
_wts_repos_added=()
if [[ "$_wts_setup_failed" -eq 0 ]]; then
  if [[ -n "$_wts_member" ]]; then
    _wts_repos=("$_wts_member" "${_wts_repos[@]}")
  fi
  for _wts_r in "${_wts_repos[@]}"; do
    if [[ " ${_wts_repos_added[*]} " == *" $_wts_r "* ]]; then
      continue
    fi
    if (cd "$_wts_task_dir" && bash "$_wts_bin/task-add-repo.sh" "$_wts_r"); then
      _wts_repos_added+=("$_wts_r")
    else
      echo "Error: could not add repo '$_wts_r' to the task."
      _wts_add_failed=1
    fi
  done
fi

# --- Finish ---

cd "$_wts_task_dir"

echo ""
if [[ "$_wts_setup_failed" -eq 1 ]]; then
  echo "Task created, but SETUP FAILED:"
else
  echo "Task ready:"
fi
echo "  Branch:    ${_wts_branch}"
echo "  Directory: ${_wts_task_dir}"
echo "  Index:     ${_wts_index}"
echo "  Repos:     ${_wts_repos_added[*]:-(none)}"
echo ""

if [[ "$_wts_setup_failed" -eq 1 ]]; then
  if [[ -t 1 ]]; then
    _wts_red=$'\033[1;31m'
    _wts_reset=$'\033[0m'
  else
    _wts_red=""
    _wts_reset=""
  fi
  echo "${_wts_red}========================================================================${_wts_reset}"
  echo "${_wts_red}  SETUP FAILED — THIS TASK MAY NOT BE CONFIGURED CORRECTLY.${_wts_reset}"
  echo "${_wts_red}${_wts_reset}"
  echo "${_wts_red}  The workspace's .facto/worktree-setup.sh exited non-zero. Its output is${_wts_reset}"
  echo "${_wts_red}  further up this run — read it before working here. No repos were added.${_wts_reset}"
  echo "${_wts_red}${_wts_reset}"
  echo "${_wts_red}  The task directory was left in place. Once you have fixed what the hook${_wts_reset}"
  echo "${_wts_red}  reported, re-run it by hand, then add repos with task-add-repo.sh:${_wts_reset}"
  echo "${_wts_red}${_wts_reset}"
  echo "${_wts_red}    FACTO_TASK_DIR=${_wts_task_dir@Q} FACTO_TASK_SLUG=${_wts_slug@Q} FACTO_TASK_INDEX=${_wts_index} \\${_wts_reset}"
  echo "${_wts_red}    FACTO_TASK_EVENT=start FACTO_TASK_REPOS='' \\${_wts_reset}"
  echo "${_wts_red}    bash ${_wts_hook@Q} ${_wts_task_dir@Q}${_wts_reset}"
  echo "${_wts_red}========================================================================${_wts_reset}"
  echo ""
fi

_wts_rc=0
if [[ "$_wts_setup_failed" -eq 1 || "$_wts_add_failed" -eq 1 ]]; then
  _wts_rc=1
fi
_wts_cleanup
if [[ "$_wts_rc" -ne 0 ]]; then
  unset _wts_rc
  return 1
fi
unset _wts_rc
