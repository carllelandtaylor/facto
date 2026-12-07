#!/usr/bin/env bash
# task-add-repo.sh — Add a repo to the current multi-repo workspace task
# Run as a command (NOT sourced); agents call it. Must be run from inside a
# workspace task directory or one of its member worktrees.
#
# Usage:
#   task-add-repo.sh <repo-name>
#
# Clones <repo-name> into the workspace (from the workspace's clone_url, with
# only an "upstream" remote) when it has never been cloned, then creates a
# worktree for it inside the task directory on the task's branch, runs the
# workspace setup hook, and prints the worktree path.

set -euo pipefail

_helper="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/facto-helper.sh"

if [[ $# -ne 1 ]]; then
  echo "Usage: task-add-repo.sh <repo-name>" >&2
  exit 1
fi
repo="$1"

# --- Preflight checks (no side effects) ---

if ! ws="$("$_helper" workspace-root 2>/dev/null)"; then
  echo "Error: not inside a Facto workspace (no .facto/workspace.json found above the current directory)." >&2
  exit 1
fi
if ! task_dir="$("$_helper" task-root 2>/dev/null)"; then
  echo "Error: not inside a workspace task. Run this from a task directory under $ws/.facto/worktrees/." >&2
  exit 1
fi

if [[ ! "$repo" =~ ^[A-Za-z0-9._-]+$ || "$repo" == "." || "$repo" == ".." ]]; then
  echo "Error: invalid repo name '$repo' (allowed: letters, digits, '.', '_', '-')." >&2
  exit 1
fi

task_json="$task_dir/task.json"
if [[ ! -f "$task_json" ]]; then
  echo "Error: $task_json not found." >&2
  exit 1
fi
branch="$(jq -r '.branch // empty' "$task_json")"
if [[ -z "$branch" ]]; then
  echo "Error: $task_json has no branch." >&2
  exit 1
fi

# Already a member only if it is a git worktree rooted exactly there (the same
# test task-repos uses); planning/, task.json and any other path is not a repo.
if [[ -e "$task_dir/$repo" ]]; then
  if [[ -d "$task_dir/$repo" ]] \
     && [[ "$(git -C "$task_dir/$repo" rev-parse --show-toplevel 2>/dev/null)" == "$(cd -P "$task_dir/$repo" && pwd -P)" ]]; then
    echo "$repo is already in this task: $task_dir/$repo"
    exit 0
  fi
  echo "Error: $task_dir/$repo already exists and is not a repo worktree; a repo named '$repo' cannot be added to this task." >&2
  exit 1
fi

# --- Clone if the repo has never been cloned into the workspace ---

main_checkout="$ws/$repo"
cloned=0
if [[ ! -e "$main_checkout" ]]; then
  cloned=1
  template="$(jq -r '.clone_url // empty' "$ws/.facto/workspace.json")"
  if [[ -z "$template" ]]; then
    echo "Error: $ws/.facto/workspace.json has no clone_url." >&2
    exit 1
  fi
  url="${template//\{repo\}/$repo}"
  echo "Cloning $repo from $url..."
  git clone --quiet --origin upstream "$url" "$main_checkout"
elif ! git -C "$main_checkout" rev-parse --git-dir >/dev/null 2>&1; then
  echo "Error: $main_checkout exists but is not a git repository." >&2
  exit 1
fi

# --- Fetch, resolve the base, create the worktree ---

if git -C "$main_checkout" remote get-url upstream >/dev/null 2>&1; then
  fetch_remote="upstream"
else
  fetch_remote="origin"
fi
# A repo cloned just now is already current. An existing clone is fetched so
# the branch starts from the latest base, but an unreachable remote (offline)
# only warns: the local remote-tracking refs still give a base.
if [[ "$cloned" -eq 0 ]] && ! git -C "$main_checkout" fetch --quiet "$fetch_remote"; then
  echo "Warning: could not fetch $fetch_remote in $main_checkout; starting from the local copy of its refs." >&2
fi

base="$(cd "$main_checkout" && "$_helper" base-ref)"

if git -C "$main_checkout" show-ref --verify --quiet "refs/heads/$branch"; then
  echo "Error: branch '$branch' already exists in $main_checkout; not reusing it." >&2
  exit 1
fi

worktree="$task_dir/$repo"
git -C "$main_checkout" worktree add --quiet --no-track -b "$branch" "$worktree" "$base"

# --- Setup hook ---
# A failing hook leaves the worktree in place; the failure is repeated in red at
# the end of the run, where it cannot scroll away (same as task-start.sh).

setup_failed=0
hook="$ws/.facto/worktree-setup.sh"
if [[ -f "$hook" ]]; then
  repos="$("$_helper" --root "$task_dir" task-repos | while IFS= read -r p; do basename "$p"; done)"
  echo "Running workspace worktree-setup hook..."
  index="$(jq -r '.index // empty' "$task_json")"
  if ! FACTO_TASK_DIR="$task_dir" \
       FACTO_TASK_SLUG="$(basename "$task_dir")" \
       FACTO_TASK_INDEX="$index" \
       FACTO_TASK_EVENT="add-repo" \
       FACTO_TASK_REPO="$repo" \
       FACTO_TASK_REPOS="$repos" \
       bash "$hook" "$task_dir"; then
    setup_failed=1
  fi
fi

echo "$worktree"

if [[ "$setup_failed" -eq 1 ]]; then
  if [[ -t 1 ]]; then
    red=$'\033[1;31m'
    reset=$'\033[0m'
  else
    red=""
    reset=""
  fi
  echo ""
  echo "${red}========================================================================${reset}"
  echo "${red}  SETUP FAILED — THIS WORKTREE MAY NOT BE CONFIGURED CORRECTLY.${reset}"
  echo "${red}${reset}"
  echo "${red}  The workspace's .facto/worktree-setup.sh exited non-zero. Its output is${reset}"
  echo "${red}  further up this run — read it before working here.${reset}"
  echo "${red}${reset}"
  echo "${red}  The worktree and branch were left in place. Once you have fixed what${reset}"
  echo "${red}  the hook reported, re-run it by hand:${reset}"
  echo "${red}${reset}"
  echo "${red}    FACTO_TASK_DIR=${task_dir@Q} FACTO_TASK_SLUG=$(basename "$task_dir") FACTO_TASK_INDEX=${index} \\${reset}"
  echo "${red}    FACTO_TASK_EVENT=add-repo FACTO_TASK_REPO=${repo} FACTO_TASK_REPOS=${repos@Q} \\${reset}"
  echo "${red}    bash ${hook@Q} ${task_dir@Q}${reset}"
  echo "${red}========================================================================${reset}"
  exit 1
fi
