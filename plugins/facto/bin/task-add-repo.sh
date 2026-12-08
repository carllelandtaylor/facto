#!/usr/bin/env bash
# task-add-repo.sh — Add a repo to the current multi-repo workspace task
# Run as a command (NOT sourced); agents call it. Must be run from inside a
# workspace task directory or one of its member worktrees.
#
# Usage:
#   task-add-repo.sh <repo-name> [--base <ref>] [--branch <name>]
#
# Clones <repo-name> into the workspace (from the workspace's clone_url, with
# only an "upstream" remote) when it has never been cloned, then creates a
# worktree for it inside the task directory, runs the workspace setup hook, and
# prints the worktree path.
#
# Which branch the worktree is on:
#   (no options)     a new branch named after the task (task.json "branch"),
#                    started from the repo's default base (facto-helper.sh base-ref)
#   --base <ref>     the same new task branch, started from <ref> instead. <ref>
#                    is a remote-tracking branch such as upstream/2.9.x, or just
#                    2.9.x for that branch on the fetch remote (upstream, else origin)
#   --branch <name>  an existing branch instead of a new one: the local branch
#                    <name>, or else origin/<name> or upstream/<name> as a new
#                    local branch tracking it. Refused when another worktree (in
#                    this task or any other) already has <name> checked out: all
#                    tasks share one set of branches per repo
#
# --base also records the ref as the branch's base (git config
# branch.<branch>.facto-base), so facto-helper.sh base-ref, and with it the PR
# skills, compare against it and open the PR against it. With --branch it only
# records the base. For a repo already in the task, --base only records the
# base: use it after moving the branch onto a different base yourself.

set -euo pipefail

_helper="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/facto-helper.sh"

_usage() {
  echo "Usage: task-add-repo.sh <repo-name> [--base <ref>] [--branch <name>]" >&2
  exit 1
}

repo="" opt_base="" opt_branch=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base)   [[ $# -ge 2 && -n "$2" ]] || _usage; opt_base="$2"; shift 2 ;;
    --branch) [[ $# -ge 2 && -n "$2" ]] || _usage; opt_branch="$2"; shift 2 ;;
    -*)       echo "Error: unknown option '$1'." >&2; _usage ;;
    *)        [[ -z "$repo" ]] || _usage; repo="$1"; shift ;;
  esac
done
[[ -n "$repo" ]] || _usage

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
if [[ -n "$opt_branch" ]] && ! git check-ref-format --branch "$opt_branch" >/dev/null 2>&1; then
  echo "Error: invalid branch name '$opt_branch'." >&2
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
    if [[ -n "$opt_branch" ]]; then
      echo "Error: $repo is already in this task ($task_dir/$repo); --branch only applies when adding it." >&2
      exit 1
    fi
    if [[ -n "$opt_base" ]]; then
      _member="$task_dir/$repo"
      _cur="$(git -C "$_member" branch --show-current)"
      if [[ -z "$_cur" ]]; then
        echo "Error: $_member has a detached HEAD; check out a branch before recording its base." >&2
        exit 1
      fi
      if git -C "$_member" remote get-url upstream >/dev/null 2>&1; then _fr="upstream"; else _fr="origin"; fi
      if git -C "$_member" rev-parse --verify --quiet "refs/remotes/$opt_base" >/dev/null; then
        _resolved="$opt_base"
      elif git -C "$_member" rev-parse --verify --quiet "refs/remotes/$_fr/$opt_base" >/dev/null; then
        _resolved="$_fr/$opt_base"
      else
        echo "Error: '$opt_base' is not a remote-tracking branch in $repo (tried $opt_base and $_fr/$opt_base; fetch first?)." >&2
        exit 1
      fi
      git -C "$_member" config "branch.$_cur.facto-base" "$_resolved"
      echo "$repo is already in this task: $task_dir/$repo"
      echo "Recorded $_resolved as the base of $_cur."
      exit 0
    fi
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
# only warns: the local remote-tracking refs still give a base. --branch may
# name a branch on the developer's fork, so origin is fetched too.
if [[ "$cloned" -eq 0 ]] && ! git -C "$main_checkout" fetch --quiet "$fetch_remote"; then
  echo "Warning: could not fetch $fetch_remote in $main_checkout; starting from the local copy of its refs." >&2
fi
if [[ -n "$opt_branch" && "$fetch_remote" != "origin" ]] \
   && git -C "$main_checkout" remote get-url origin >/dev/null 2>&1 \
   && ! git -C "$main_checkout" fetch --quiet origin; then
  echo "Warning: could not fetch origin in $main_checkout; using the local copy of its refs." >&2
fi

# --base: a remote-tracking branch, given in full or by its name on the fetch remote.
resolved_base=""
if [[ -n "$opt_base" ]]; then
  if git -C "$main_checkout" rev-parse --verify --quiet "refs/remotes/$opt_base" >/dev/null; then
    resolved_base="$opt_base"
  elif git -C "$main_checkout" rev-parse --verify --quiet "refs/remotes/$fetch_remote/$opt_base" >/dev/null; then
    resolved_base="$fetch_remote/$opt_base"
  else
    echo "Error: '$opt_base' is not a remote-tracking branch in $main_checkout (tried $opt_base and $fetch_remote/$opt_base)." >&2
    exit 1
  fi
fi

worktree="$task_dir/$repo"

if [[ -n "$opt_branch" ]]; then
  # All tasks share the repo's branches, and git allows a branch in one worktree at a time.
  in_use="$(git -C "$main_checkout" worktree list --porcelain \
    | awk -v want="branch refs/heads/$opt_branch" '/^worktree /{wt=substr($0,10)} $0==want{print wt}')"
  if [[ -n "$in_use" ]]; then
    echo "Error: branch '$opt_branch' is already checked out at $in_use; a branch can be in only one worktree (all tasks share the repo's branches)." >&2
    exit 1
  fi
  if git -C "$main_checkout" show-ref --verify --quiet "refs/heads/$opt_branch"; then
    git -C "$main_checkout" worktree add --quiet "$worktree" "$opt_branch"
    from="existing branch $opt_branch"
  else
    from=""
    for r in origin upstream; do
      if git -C "$main_checkout" rev-parse --verify --quiet "refs/remotes/$r/$opt_branch" >/dev/null; then
        git -C "$main_checkout" worktree add --quiet --track -b "$opt_branch" "$worktree" "$r/$opt_branch"
        from="branch $opt_branch, tracking $r/$opt_branch"
        break
      fi
    done
    if [[ -z "$from" ]]; then
      echo "Error: no branch '$opt_branch' in $main_checkout (looked for a local branch, origin/$opt_branch and upstream/$opt_branch)." >&2
      exit 1
    fi
  fi
  new_branch="$opt_branch"
else
  if [[ -n "$resolved_base" ]]; then
    base="$resolved_base"
  else
    base="$(cd "$main_checkout" && "$_helper" base-ref)"
  fi
  if git -C "$main_checkout" show-ref --verify --quiet "refs/heads/$branch"; then
    echo "Error: branch '$branch' already exists in $main_checkout; not reusing it." >&2
    exit 1
  fi
  git -C "$main_checkout" worktree add --quiet --no-track -b "$branch" "$worktree" "$base"
  from="new branch $branch from $base"
  new_branch="$branch"
fi

if [[ -n "$resolved_base" ]]; then
  git -C "$main_checkout" config "branch.$new_branch.facto-base" "$resolved_base"
  from="$from; base recorded as $resolved_base"
fi
echo "$repo: $from"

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
