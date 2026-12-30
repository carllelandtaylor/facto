#!/usr/bin/env bash
set -euo pipefail

# facto-helper.sh — internal resolver for Facto's skills.
#
# This is the single read-only chokepoint the Facto skills shell out to in order
# to answer questions about the current repo and task: it reads the host repo's
# .facto/settings.json and inspects git state to resolve tracker config, the
# active issue number, the canonical task slug, and the per-task planning-doc
# directory. Centralizing that logic here (slug normalization, the "UNKNOWN-"
# convention, the tasks_dir override) keeps it out of the individual skills.
#
# NOT a user command. You are not meant to run this by hand — the skills and the
# task-*.sh scripts call it for you. It changes nothing; every subcommand is a
# lookup that prints to stdout (or sets an exit code).
#
# Usage (invoked by skills, not humans): facto-helper.sh [--root <path>] <subcommand> [args...]
#
# Options:
#   --root <path>              — use <path> as the repo root instead of git rev-parse --show-toplevel
#                                (also the start point for workspace detection instead of the cwd)
#
# Subcommands:
#   tracker.exists             — exit 0 if .facto/settings.json exists and has .tracker; exit 1 otherwise (silent)
#   tracker.field <jq-path>    — print .tracker.<jq-path> to stdout
#   current-issue              — print the active issue's identifier to stdout: a number on a
#                                github-issues tracker ("113"), a team-scoped identifier on a
#                                linear tracker ("SIO-9", uppercased)
#   task-slug                  — print the canonical task slug for the current worktree/branch
#   task-dir [<slug>]          — print the absolute per-task planning-doc dir (<root>/facto-tasks/<slug>
#                                by default; override the "facto-tasks" segment via .tasks_dir in
#                                .facto/settings.json). With <slug>, resolve the dir for that slug
#                                instead of deriving it
#   push-plan                  — print the push plan for the current branch as key=value lines:
#                                branch, remote_branch (absent|present), remote_sha, base, ahead,
#                                behind, action (nothing-to-push|first-push|push|force-with-lease),
#                                command. Keyed on whether origin/<branch> exists — NOT on @{u}, which
#                                on a task-start.sh branch points at origin/<main>. Read-only, but
#                                unlike every other subcommand it makes one network call (git ls-remote).
#   workspace-root             — print the multi-repo workspace root (the nearest ancestor holding
#                                .facto/workspace.json); exit 1 when not in a workspace. A linked
#                                worktree of a member repo outside any workspace task is a single-repo
#                                task, so there this and every other subcommand answer as single-repo
#   task-root                  — print the task root: the workspace task directory in a workspace
#                                task, the git toplevel in single-repo mode; exit 1 in a workspace
#                                outside any task
#   task-repos                 — print the absolute path of each repo in the task, one per line: every
#                                git worktree directly inside the task directory (sorted) in a
#                                workspace task, the current toplevel in single-repo mode or in a
#                                workspace repo outside any task; exit 1 at the workspace root
#   task-docs-committed        — print "no" anywhere in a workspace (its planning docs are never
#                                committed), "yes" otherwise
#   base-ref                   — print the ref the current repo's branch compares against, e.g.
#                                origin/main or upstream/master: the base recorded for the branch in
#                                git config branch.<branch>.facto-base (task-add-repo.sh --base writes
#                                it) when that ref exists; otherwise <remote>/<default branch>, where
#                                the remote is "upstream" if it exists in a workspace and "origin"
#                                otherwise (always "origin" in single-repo mode). No network call;
#                                exit 1 when no remote ref resolves
#   pr-target                  — print where the current repo's PR lives, as three lines:
#                                repo=<owner>/<name>, head=<fork owner>:<branch> and base=<branch>.
#                                In a workspace, for a repo with an "upstream" remote, repo= is the
#                                upstream slug and head= names the fork branch (empty when there is
#                                no origin yet). base= is the branch part of the recorded
#                                branch.<branch>.facto-base, empty when none is recorded (the PR then
#                                targets the default branch). Otherwise all three are empty: gh's
#                                defaults are right. No network call
#   pr-initial-state           — print "draft" or "open": the state facto:pr gives a newly created PR,
#                                from .pr.initial_state in .facto/settings.json. Missing file, absent
#                                key, malformed JSON, or an unknown value or non-object "pr" key
#                                (both warned on stderr) → "open"

# Parse optional --root <path> flag before the subcommand
EXPLICIT_ROOT=""
while [[ "${1:-}" == "--root" ]]; do
  if [[ $# -lt 2 ]]; then
    echo "ERROR: --root requires a path argument" >&2
    exit 1
  fi
  EXPLICIT_ROOT="$2"
  shift 2
done

# Validate explicit root if provided
if [[ -n "$EXPLICIT_ROOT" ]]; then
  if [[ ! -d "$EXPLICIT_ROOT" ]]; then
    echo "ERROR: --root path does not exist or is not a directory: $EXPLICIT_ROOT" >&2
    exit 1
  fi
fi

subcommand="${1:-}"

# ── Multi-repo workspace detection ───────────────────────────────────────────
# A workspace is a plain directory of sibling repos marked by
# .facto/workspace.json; a workspace task is <ws>/.facto/worktrees/<slug>/ holding
# one git worktree per member repo. Detection keys on the marker file alone, never
# on the .facto/worktrees path shape, because Facto's own single-repo worktrees
# live at <repo>/.facto/worktrees/<slug> too. Neither a workspace root nor a task
# directory is a git repo, so this walk must not touch git.
if [[ -n "$EXPLICIT_ROOT" ]]; then
  START_DIR="$(cd -P "$EXPLICIT_ROOT" && pwd -P)"
else
  START_DIR="$(pwd -P)"
fi

_find_workspace_root() {
  local d="$1"
  while :; do
    if [[ -f "$d/.facto/workspace.json" ]]; then
      printf '%s\n' "$d"
      return 0
    fi
    [[ "$d" == "/" ]] && return 1
    d="$(dirname "$d")"
  done
}

WS_ROOT="$(_find_workspace_root "$START_DIR")" || WS_ROOT=""

# Print the task directory when START_DIR is at or below <ws>/.facto/worktrees/<slug>.
_workspace_task_dir() {
  [[ -n "$WS_ROOT" ]] || return 1
  local prefix="$WS_ROOT/.facto/worktrees/"
  [[ "$START_DIR" == "$prefix"* ]] || return 1
  local rest="${START_DIR#"$prefix"}"
  local slug="${rest%%/*}"
  [[ -n "$slug" ]] || return 1
  printf '%s\n' "$prefix$slug"
}

TASK_DIR_WS="$(_workspace_task_dir)" || TASK_DIR_WS=""

# A linked worktree of a member repo outside any workspace task is a single-repo
# task made before the workspace existed (<repo>/.facto/worktrees/<slug>). It is
# not part of the workspace: every subcommand, workspace-root included, answers
# for it as in single-repo mode, so task-start/end/list and the skills all keep
# treating it as the single-repo task it is.
if [[ -n "$WS_ROOT" && -z "$TASK_DIR_WS" ]]; then
  _gd="$(git -C "$START_DIR" rev-parse --path-format=absolute --git-dir 2>/dev/null)" || _gd=""
  _gcd="$(git -C "$START_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || _gcd=""
  # A member's main checkout that is itself a linked worktree of a clone kept
  # elsewhere sits directly in the workspace root, and stays a member.
  _gtop="$(git -C "$START_DIR" rev-parse --show-toplevel 2>/dev/null)" || _gtop=""
  if [[ -n "$_gd" && -n "$_gcd" && "$_gd" != "$_gcd" && "$(dirname "$_gtop")" != "$WS_ROOT" ]]; then
    WS_ROOT=""
  fi
fi

# Resolve the host repo root lazily: a workspace root and a task directory are not
# git repos, so resolving it up front would fail every subcommand there.
_resolve_host_root() {
  if [[ -z "${HOST_ROOT:-}" ]]; then
    HOST_ROOT="${EXPLICIT_ROOT:-$(git rev-parse --show-toplevel)}"
  fi
}

if [[ -n "$WS_ROOT" ]]; then
  # Settings live at the workspace root; the file is optional there.
  CONFIG="$WS_ROOT/.facto/settings.json"
elif [[ "$subcommand" == "workspace-root" ]]; then
  # Answers "not in a workspace" even outside any git repo.
  exit 1
else
  _resolve_host_root
  CONFIG="$HOST_ROOT/.facto/settings.json"
fi

# Resolve the per-task planning-doc base dir. Default "facto-tasks" (relative to the
# repo root); override via the top-level .tasks_dir in .facto/settings.json. An absolute
# .tasks_dir is honored as-is; a relative one is resolved under the repo root. Works
# config-free — when settings.json is absent or has no .tasks_dir, the default applies.
_tasks_base() {
  local dir="facto-tasks"
  if [[ -f "$CONFIG" ]]; then
    local configured
    configured="$(jq -r '.tasks_dir // empty' "$CONFIG" 2>/dev/null)" || configured=""
    [[ -n "$configured" ]] && dir="$configured"
  fi
  if [[ "$dir" = /* ]]; then
    printf '%s\n' "$dir"
  else
    printf '%s\n' "$HOST_ROOT/$dir"
  fi
}

# Normalize a task slug: issue-backed slugs and already-"UNKNOWN-" slugs pass
# through unchanged; anything else gets the "UNKNOWN-" prefix so a missing issue
# is explicit rather than looking like a dropped number. Three forms count as
# issue-backed: a GitHub number ("113-…"), a tracker key such as a Linear
# identifier ("sio-9-…") or a JIRA key ("trunk-6915_…"), and the "UNKNOWN-"
# marker itself. Workspace tasks join their parts with "_" and may be named
# by keys alone ("trunk-6915_bed-44"), so "_" or the end also ends the key.
_normalize_slug() {
  local s="$1"
  if [[ ! "$s" =~ ^([0-9]+|UNKNOWN|[a-z][a-z0-9]*-[0-9]+)([-_]|$) ]]; then
    s="UNKNOWN-$s"
  fi
  printf '%s\n' "$s"
}

# ──────────────────────────────────────────────────────────────────────────────
# workspace-root / task-root / task-repos / task-docs-committed — mode queries.
# These are the one place the standalone-vs-workspace distinction is answered;
# skills and scripts ask here instead of detecting the mode themselves.
# ──────────────────────────────────────────────────────────────────────────────
if [[ "$subcommand" == "workspace-root" ]]; then
  [[ -n "$WS_ROOT" ]] || exit 1
  printf '%s\n' "$WS_ROOT"
  exit 0
fi

if [[ "$subcommand" == "task-root" ]]; then
  if [[ -n "$TASK_DIR_WS" ]]; then
    printf '%s\n' "$TASK_DIR_WS"
    exit 0
  fi
  # In a workspace but outside any task there is no task root.
  [[ -n "$WS_ROOT" ]] && exit 1
  printf '%s\n' "$HOST_ROOT"
  exit 0
fi

if [[ "$subcommand" == "task-repos" ]]; then
  if [[ -n "$TASK_DIR_WS" ]]; then
    # Membership is "is a git worktree", not a list kept in task.json, so a
    # worktree an agent adds by hand still counts. Requiring the toplevel to
    # equal the directory excludes plain subdirs like planning/ even if the task
    # directory ever ends up inside some enclosing repo.
    # dotglob: a repo name may start with a dot (.github); nullglob: an empty
    # task prints nothing.
    shopt -s dotglob nullglob
    for d in "$TASK_DIR_WS"/*/; do
      d="${d%/}"
      [[ -d "$d" ]] || continue
      top="$(git -C "$d" rev-parse --show-toplevel 2>/dev/null)" || continue
      [[ "$top" == "$(cd -P "$d" && pwd -P)" ]] && printf '%s\n' "$d"
    done | sort
    exit 0
  fi
  if [[ -n "$WS_ROOT" ]]; then
    # In a workspace but outside any task (a member's main checkout, or a
    # single-repo worktree made inside one): the task is the repo itself, so
    # skills that loop over task-repos still act on it. Nowhere at all outside
    # a repo (the workspace root).
    git -C "$START_DIR" rev-parse --show-toplevel 2>/dev/null || exit 1
    exit 0
  fi
  printf '%s\n' "$HOST_ROOT"
  exit 0
fi

if [[ "$subcommand" == "task-docs-committed" ]]; then
  # Workspace planning docs live in the untracked task directory; committing
  # them to a member repo would put them in the upstream PR. Outside a task
  # (a member's main checkout) task-dir points outside any repo, so the answer
  # is "no" anywhere in a workspace.
  if [[ -n "$WS_ROOT" ]]; then echo "no"; else echo "yes"; fi
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# base-ref — the ref a branch compares against, for the repo containing the
# current directory (a member main checkout or worktree in a workspace). Reads
# local remote-tracking refs only; no network call.
# ──────────────────────────────────────────────────────────────────────────────
# The base recorded for the current branch by task-add-repo.sh --base, when it
# still names an existing remote-tracking ref; empty otherwise.
_recorded_base() {
  local b fb
  b="$(git -C "$START_DIR" branch --show-current 2>/dev/null)" || return 0
  [[ -n "$b" ]] || return 0
  fb="$(git -C "$START_DIR" config --get "branch.$b.facto-base" 2>/dev/null)" || return 0
  if [[ -n "$fb" ]] && git -C "$START_DIR" rev-parse --verify --quiet "refs/remotes/$fb" >/dev/null 2>&1; then
    printf '%s\n' "$fb"
  fi
}

if [[ "$subcommand" == "base-ref" ]]; then
  recorded="$(_recorded_base)"
  if [[ -n "$recorded" ]]; then
    printf '%s\n' "$recorded"
    exit 0
  fi
  remote="origin"
  if [[ -n "$WS_ROOT" ]] && git -C "$START_DIR" remote get-url upstream >/dev/null 2>&1; then
    remote="upstream"
  fi
  ref="$(git -C "$START_DIR" symbolic-ref --short "refs/remotes/$remote/HEAD" 2>/dev/null)" || ref=""
  if [[ -n "$ref" ]] && git -C "$START_DIR" rev-parse --verify --quiet "$ref" >/dev/null 2>&1; then
    printf '%s\n' "$ref"
    exit 0
  fi
  for b in main master; do
    if git -C "$START_DIR" rev-parse --verify --quiet "refs/remotes/$remote/$b" >/dev/null 2>&1; then
      printf '%s\n' "$remote/$b"
      exit 0
    fi
  done
  echo "ERROR: could not resolve a base ref: no $remote/HEAD, $remote/main or $remote/master" >&2
  exit 1
fi

# ──────────────────────────────────────────────────────────────────────────────
# pr-target — the repo a PR is opened on and the head it is opened from. In a
# workspace a PR goes from the developer's fork (origin) to the upstream repo,
# so gh needs --repo and --head; a single-repo project uses gh's defaults.
# ──────────────────────────────────────────────────────────────────────────────
_slug_from_url() { # <remote url> → <owner>/<name>, for https, ssh and scp-style URLs
  local u="${1%/}"
  u="${u%.git}"
  u="${u//:/\/}"
  local name="${u##*/}"
  u="${u%/*}"
  printf '%s/%s\n' "${u##*/}" "$name"
}

if [[ "$subcommand" == "pr-target" ]]; then
  repo="" head="" base=""
  if [[ -n "$WS_ROOT" ]] && up_url="$(git -C "$START_DIR" remote get-url upstream 2>/dev/null)"; then
    repo="$(_slug_from_url "$up_url")"
    recorded="$(_recorded_base)"
    [[ -n "$recorded" ]] && base="${recorded#*/}"
    if origin_url="$(git -C "$START_DIR" remote get-url origin 2>/dev/null)"; then
      branch="$(git -C "$START_DIR" branch --show-current)"
      fork="$(_slug_from_url "$origin_url")"
      head="${fork%%/*}:${branch}"
    fi
  fi
  printf 'repo=%s\nhead=%s\nbase=%s\n' "$repo" "$head" "$base"
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# tracker.exists
# ──────────────────────────────────────────────────────────────────────────────
if [[ "$subcommand" == "tracker.exists" ]]; then
  if [[ -f "$CONFIG" ]] && jq -e '.tracker' "$CONFIG" >/dev/null 2>&1; then
    exit 0
  fi
  exit 1
fi

# ──────────────────────────────────────────────────────────────────────────────
# task-slug / task-dir — per-task planning-doc directory. task-slug is git-only;
# task-dir derives the slug the same way, then resolves the base dir (default
# facto-tasks, or .tasks_dir from settings.json when present — see _tasks_base).
# ──────────────────────────────────────────────────────────────────────────────
if [[ "$subcommand" == "task-slug" ]]; then
  # In a workspace task the slug is the task directory's name — also from inside
  # a member worktree, whose own basename is the repo name, not the slug.
  if [[ -n "$TASK_DIR_WS" ]]; then
    _normalize_slug "$(basename "$TASK_DIR_WS")"
    exit 0
  fi
  # At a workspace root (not a repo) there is no task and no slug.
  if [[ -n "$WS_ROOT" ]] && ! git -C "$START_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    exit 1
  fi
  _resolve_host_root
  # Derive a base slug from the worktree/branch, then normalize it (see below).
  base=""
  # Inside a worktree, the directory basename is the canonical slug — it matches
  # what task-start.sh named the worktree. Detect a worktree by comparing the
  # per-worktree git-dir against the shared git-common-dir.
  git_dir="$(git rev-parse --path-format=absolute --git-dir 2>/dev/null)" || true
  common_dir="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || true
  if [[ -n "$git_dir" && -n "$common_dir" && "$git_dir" != "$common_dir" ]]; then
    base="$(basename "$HOST_ROOT")"
  else
    # Not a worktree (e.g. a feature branch in the main checkout): derive the
    # slug from the branch name minus its prefix.
    branch="$(git branch --show-current 2>/dev/null)" || true
    if [[ -n "$branch" && "$branch" != "main" && "$branch" != "master" ]]; then
      base="${branch#*/}"
    fi
  fi
  # Detached HEAD or on the default branch — caller must ask the developer.
  [[ -z "$base" ]] && exit 1
  _normalize_slug "$base"
  exit 0
fi

if [[ "$subcommand" == "task-dir" ]]; then
  # Optional explicit slug: `task-dir <slug>` resolves the dir for a given slug
  # (used by callers that have to ask the developer when no slug is derivable).
  # It's normalized the same way, so callers never construct the path themselves.
  explicit_slug="${2:-}"
  if [[ -n "$WS_ROOT" ]]; then
    # Workspace planning docs sit in the task directory itself, not under tasks_dir.
    if [[ -n "$explicit_slug" ]]; then
      slug="$(_normalize_slug "$explicit_slug")"
      echo "$WS_ROOT/.facto/worktrees/$slug/planning"
      exit 0
    fi
    [[ -n "$TASK_DIR_WS" ]] && { echo "$TASK_DIR_WS/planning"; exit 0; }
    # At the workspace root or in a member's main checkout there is no task.
    exit 1
  fi
  if [[ -n "$explicit_slug" ]]; then
    slug="$(_normalize_slug "$explicit_slug")"
  elif [[ -n "$EXPLICIT_ROOT" ]]; then
    slug="$("$0" --root "$EXPLICIT_ROOT" task-slug)" || exit 1
  else
    slug="$("$0" task-slug)" || exit 1
  fi
  echo "$(_tasks_base)/$slug"
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# push-plan
# ──────────────────────────────────────────────────────────────────────────────
#
# Answers "how should this branch be pushed?" for facto:pr and task-end.sh.
#
# The decision keys on whether a SAME-NAMED remote branch exists, never on
# @{u}. Those are independent: `git worktree add --track ... origin/main` (what
# task-start.sh used to do) sets an upstream of origin/<main> on a branch that
# has never been pushed, so "has an upstream" is not evidence of a remote copy.
# Reading @{u} here is what caused Issue #116.
#
# Resolve the default branch name without a network call. refs/remotes/origin/HEAD
# is frequently unset in a task worktree, so it cannot be relied on alone.
_resolve_main_branch() {
  local ref
  ref="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null)" || ref=""
  if [[ -n "$ref" ]]; then
    echo "${ref#origin/}"
    return 0
  fi
  if git rev-parse --verify --quiet origin/main >/dev/null 2>&1; then
    echo "main"
    return 0
  fi
  if git rev-parse --verify --quiet origin/master >/dev/null 2>&1; then
    echo "master"
    return 0
  fi
  echo "main"
}

if [[ "$subcommand" == "push-plan" ]]; then
  branch="$(git branch --show-current 2>/dev/null)" || branch=""
  if [[ -z "$branch" ]]; then
    echo "ERROR: not on a branch" >&2
    exit 1
  fi

  if ! git remote get-url origin >/dev/null 2>&1; then
    echo "ERROR: no 'origin' remote" >&2
    exit 1
  fi

  # Authoritative: asks the remote directly, so it is correct even when the
  # local remote-tracking refs have never been fetched. A failure here must not
  # be mistaken for "no remote branch" — that would silently downgrade a
  # force-with-lease to a first-push.
  if ! ls_remote_out="$(git ls-remote --heads origin "$branch" 2>/dev/null)"; then
    echo "ERROR: could not reach 'origin' to list remote branches" >&2
    exit 1
  fi
  # ls-remote patterns match the TAIL of a ref, so asking for "sio-9-app" also
  # returns "refs/heads/carllelandtaylor/sio-9-app" — and that prefixed form is
  # exactly the Linear branch convention. Taking the first line would report a
  # never-pushed branch as present. Match the full ref path exactly instead.
  remote_sha="$(printf '%s\n' "$ls_remote_out" \
    | awk -F'\t' -v r="refs/heads/${branch}" '$2 == r { print $1; exit }')" || remote_sha=""

  local_sha="$(git rev-parse HEAD 2>/dev/null)" || local_sha=""

  if [[ -z "$remote_sha" ]]; then
    # ── No same-named remote branch: this branch has never been pushed. ───────
    remote_branch="absent"
    # In a workspace, origin is usually the developer's fork and the branch was
    # started from upstream, so origin/<default> can be far behind the branch's
    # real start point. Counting against it made a branch with no new commits
    # look like it had every upstream commit the fork lacks still to push.
    # Count against the same base-ref the branch was created from instead.
    if [[ -n "$WS_ROOT" ]] && ws_base="$("$0" ${EXPLICIT_ROOT:+--root "$EXPLICIT_ROOT"} base-ref 2>/dev/null)"; then
      base="$ws_base"
    else
      main_branch="$(_resolve_main_branch)"
      base="origin/${main_branch}"
      if ! git rev-parse --verify --quiet "$base" >/dev/null 2>&1; then
        base="$main_branch"
      fi
    fi

    if git rev-parse --verify --quiet "$base" >/dev/null 2>&1; then
      ahead="$(git rev-list --count "${base}..HEAD" 2>/dev/null)" || ahead=0
    else
      # Nothing to measure against (no main ref at all) — treat any commit as
      # pushable rather than claiming there is nothing to do.
      base=""
      ahead=1
    fi
    behind=0

    if [[ "$ahead" -eq 0 ]]; then
      action="nothing-to-push"
      push_cmd=""
    else
      action="first-push"
      push_cmd="git push -u origin ${branch}"
    fi
  else
    # ── A same-named remote branch exists. ───────────────────────────────────
    remote_branch="present"
    base="origin/${branch}"

    if [[ "$remote_sha" == "$local_sha" ]]; then
      action="nothing-to-push"
      push_cmd=""
      ahead=0
      behind=0
    elif git cat-file -e "${remote_sha}^{commit}" 2>/dev/null \
      && git merge-base --is-ancestor "$remote_sha" HEAD 2>/dev/null; then
      # Fast-forward. Push an explicit refspec so push.default cannot redirect
      # this at origin/<main> — the destructive variant described in Issue #116.
      action="push"
      push_cmd="git push origin ${branch}"
      ahead="$(git rev-list --count "${remote_sha}..HEAD" 2>/dev/null)" || ahead=0
      behind=0
    else
      # Diverged, or the remote object was never fetched.
      #
      # The lease is deliberately the DEFAULT form, with no explicit value. It
      # leases against refs/remotes/origin/<branch> — what this clone last saw —
      # which is exactly the question --force-with-lease exists to ask. Pinning
      # it to the SHA just read from the remote would be tautological: that
      # value always matches, so the push could never be refused and the lease
      # would silently degrade to a bare --force. Its staleness is the signal,
      # not a defect. When the remote-tracking ref is missing entirely (this
      # branch was never fetched) git refuses too, which is right — we cannot
      # know what we would be destroying.
      action="force-with-lease"
      push_cmd="git push --force-with-lease origin ${branch}"
      if git cat-file -e "${remote_sha}^{commit}" 2>/dev/null; then
        counts="$(git rev-list --left-right --count "${remote_sha}...HEAD" 2>/dev/null)" || counts=""
        if [[ -n "$counts" ]]; then
          behind="$(printf '%s' "$counts" | cut -f1)"
          ahead="$(printf '%s' "$counts" | cut -f2)"
        else
          behind="unknown"
          ahead="unknown"
        fi
      else
        # Divergence cannot be measured without the object locally.
        behind="unknown"
        ahead="unknown"
      fi
    fi
  fi

  echo "branch=${branch}"
  echo "remote_branch=${remote_branch}"
  echo "remote_sha=${remote_sha}"
  echo "base=${base}"
  echo "ahead=${ahead}"
  echo "behind=${behind}"
  echo "action=${action}"
  echo "command=${push_cmd}"
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# pr-initial-state — whether facto:pr creates a new PR as a draft. Reads the
# top-level .pr.initial_state ("draft" | "open"). Config-free like task-dir: a
# missing file, an absent or null key, or malformed JSON all mean "open". An
# unknown value, or a "pr" key that is not an object, warns on stderr and also
# means "open" — a typo must never block PR creation.
# ──────────────────────────────────────────────────────────────────────────────
if [[ "$subcommand" == "pr-initial-state" ]]; then
  state=""
  pr_type=""
  if [[ -f "$CONFIG" ]]; then
    pr_type="$(jq -r '.pr | type' "$CONFIG" 2>/dev/null)" || pr_type=""
  fi
  case "$pr_type" in
    object)
      # tostring so a non-string value (false, 1, …) reaches the warning below
      state="$(jq -r '.pr.initial_state | if . == null then empty else tostring end' "$CONFIG" 2>/dev/null)" || state=""
      ;;
    ""|null) ;;
    *)
      echo "WARNING: .pr must be an object like {\"initial_state\": \"draft\"}; got a $pr_type — using \"open\"" >&2
      ;;
  esac
  case "$state" in
    draft|open) echo "$state" ;;
    "")         echo "open" ;;
    *)
      echo "WARNING: .pr.initial_state must be \"draft\" or \"open\"; got \"$state\" — using \"open\"" >&2
      echo "open"
      ;;
  esac
  exit 0
fi

# All remaining subcommands need the config to exist
if [[ ! -f "$CONFIG" ]]; then
  echo "ERROR: .facto/settings.json not found at $CONFIG" >&2
  exit 1
fi

# ──────────────────────────────────────────────────────────────────────────────
# tracker.field <jq-path>
# ──────────────────────────────────────────────────────────────────────────────
if [[ "$subcommand" == "tracker.field" ]]; then
  path="${2:-}"
  if [[ -z "$path" ]]; then
    echo "ERROR: tracker.field requires a jq path argument" >&2
    exit 1
  fi

  # Special-case: repo — if null, resolve from git remote
  if [[ "$path" == "repo" ]]; then
    raw_value=$(jq -r ".tracker.repo" "$CONFIG")
    if [[ "$raw_value" == "null" || -z "$raw_value" ]]; then
      (cd "${HOST_ROOT:-$WS_ROOT}" && gh repo view --json nameWithOwner -q .nameWithOwner)
    else
      echo "$raw_value"
    fi
    exit 0
  fi

  # Detect whether the value is a scalar (string/number/boolean) or a container (array/object)
  value_type=$(jq -r ".tracker.${path} | type" "$CONFIG" 2>/dev/null) || {
    echo "ERROR: failed to parse .tracker.${path} from $CONFIG" >&2
    exit 1
  }

  case "$value_type" in
    string|number|boolean)
      jq -r ".tracker.${path}" "$CONFIG"
      ;;
    null)
      # Return empty string and exit 0 for legitimate null fields
      echo ""
      exit 0
      ;;
    array|object)
      jq -c ".tracker.${path}" "$CONFIG"
      ;;
    *)
      echo "ERROR: unexpected type '$value_type' for .tracker.${path}" >&2
      exit 1
      ;;
  esac
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# current-issue
# ──────────────────────────────────────────────────────────────────────────────
if [[ "$subcommand" == "current-issue" ]]; then
  # Workspace tasks run without a tracker.
  [[ -n "$TASK_DIR_WS" ]] && exit 1
  # 1. Check task.json (worktree-local task file)
  task_json_path="$(git rev-parse --git-path task.json 2>/dev/null)" || true
  if [[ -n "$task_json_path" && -f "$task_json_path" ]]; then
    issue_num=$(jq -r '.issue_number // empty' "$task_json_path" 2>/dev/null) || true
    if [[ -n "$issue_num" && "$issue_num" != "null" ]]; then
      echo "$issue_num"
      exit 0
    fi
  fi

  # 2. Try branch name pattern
  branch="$(git branch --show-current 2>/dev/null)" || true
  if [[ -z "$branch" ]]; then
    exit 1
  fi

  # Propagate --root to the recursive call so the same config root is used
  if [[ -n "$EXPLICIT_ROOT" ]]; then
    pattern="$("$0" --root "$EXPLICIT_ROOT" tracker.field branch_issue_pattern)"
  else
    pattern="$("$0" tracker.field branch_issue_pattern)"
  fi
  if [[ -z "$pattern" ]]; then
    exit 1
  fi

  # Strip Perl named-group syntax (?<name>...) → (...) for bash =~ compatibility
  basic_pattern=$(echo "$pattern" | sed 's/(?<[a-zA-Z_][a-zA-Z0-9_]*>/(/g')

  if [[ "$branch" =~ $basic_pattern ]]; then
    issue_id="${BASH_REMATCH[1]}"
    # Linear branch names carry the identifier lowercased ("sio-9"); Linear's
    # canonical form is uppercase ("SIO-9"), and its API echoes that. Normalize
    # here so no caller has to.
    if [[ -n "$EXPLICIT_ROOT" ]]; then
      tracker_type="$("$0" --root "$EXPLICIT_ROOT" tracker.field type)"
    else
      tracker_type="$("$0" tracker.field type)"
    fi
    if [[ "$tracker_type" == "linear" ]]; then
      issue_id="${issue_id^^}"
    fi
    echo "$issue_id"
    exit 0
  fi

  exit 1
fi

# ──────────────────────────────────────────────────────────────────────────────
# Unknown subcommand
# ──────────────────────────────────────────────────────────────────────────────
echo "ERROR: unknown subcommand '$subcommand'" >&2
echo "Usage: facto-helper.sh [--root <path>] tracker.exists | tracker.field <path> | current-issue | task-slug | task-dir | push-plan | base-ref | pr-target | pr-initial-state | workspace-root | task-root | task-repos | task-docs-committed" >&2
exit 1
