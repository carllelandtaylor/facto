# Implementation Plan: Multi-repo workspaces for Facto's task system

**Requirements and specs:** The developer's request in the `/facto:plan-implementation` session of 2026-11-20 to 2026-12-07 ("facto: multirepo"), and the decisions made in that session. The example workspace is `/home/carltaylor/git/openmrs`. There is no issue and no PRD.
**Created:** 2026-12-07

---

## Requirements Summary

- **The goal.** The developer can work on several tasks at once on one machine, and the tasks are isolated from each other. Each task touches one or more of the repos in a multi-repo workspace such as `/home/carltaylor/git/openmrs`. That directory is not a git repo; it holds sibling git repos.
- **Cases the design must handle:**
  - full-stack tasks that change a backend repo and a frontend repo;
  - tasks that make the same kind of change in many repos;
  - a frontend task tested against a backend that does not contain another task's backend changes.
- **Repos are not known when the task starts.** The agent working on the task finds out which repos it needs, usually while planning or reproducing a bug, and adds them during the task. A repo that has never been cloned is cloned at that point.
- **Single-repo projects must keep working exactly as they do today.** That includes this repo.
- **Facto contains nothing specific to OpenMRS.** Docker images, the `nightly` tag, ports, `--sources` and `portal:` links all live in files the developer owns under `/home/carltaylor/git/openmrs/`. Facto provides generic hooks and values.

## Key Decisions

| # | Decision | Options considered | Chosen | Rationale |
|---|---|---|---|---|
| 1 | Overall model | A: workspace task directory with one worktree per repo. B: linked per-repo tasks. C: a superproject with submodules. | A | One mechanism covers all the task shapes. A task that does not include a repo cannot see changes to it. |
| 1b | Where worktrees live | Real worktrees inside the task directory; or real worktrees in each repo's `.facto/worktrees/` with symlinks in the task directory; or the reverse | Real worktrees inside the task directory, no symlinks | Tested with Claude Code 2.1.339. Through a symlink in the task directory, edits were denied and Grep/Glob did not descend into the repo. Real directories inside the session's working directory work. |
| 2 | Planning docs for workspace tasks | A workspace git repo; inside the task directory; the lead repo | Inside the task directory, not committed, deleted when the task ends | Simplest option. Committing them to a member repo would put them into the upstream PR. |
| 3 | Running the app (which version of each repo runs) | Hooks only; Facto manages a baseline of each repo; Facto builds and wires OpenMRS itself | Hooks only | Keeps Facto generic. The developer's OpenMRS hook starts a per-task stack from the `nightly` images. |
| 4 | Keeping test-only wiring edits (e.g. `portal:` links) out of commits | Patch mechanism; `skip-worktree`; trust the agents | Trust the agents | `facto:commit-or-amend` already says to stage only intentional changes. |
| 5 | Adding repos mid-task | Fixed at start; added during the task | Added with an agent-callable `task-add-repo.sh` | Repos are discovered during planning. |
| 5b | Where new clones come from | Clone from the upstream org with no fork; fork immediately | Clone with only an `upstream` remote. `facto:pr` forks later, after asking. | Forking creates a public repo on the developer's account, so it should wait until a PR is actually needed. |
| 6 | Base branch of each repo | Auto-detect; configure | Auto-detect. In workspace mode, `upstream/<default>` if an `upstream` remote exists, otherwise `origin/<default>`. Single-repo mode keeps `origin/<default>`. | Matches the fork convention. Leaves single-repo behaviour unchanged. |
| 7 | Cross-repo PRs | — | One PR per changed repo, each with a "Related PRs" section linking the others. Merge order is stated in the plan, not enforced. No bulk "apply this change to every repo" driver. | — |
| 8 | JIRA tracker support, and JIRA keys in slugs | — | Out of scope; separate issue | There is often a separate JIRA issue per repo, so slugs need more thought. Workspace tasks run without a tracker. |
| 9 | Backend for each task | Shared baseline backend; one per task; shared by default with a flag | One per task, started by the developer's workspace hook | Simpler: no task can see another task's data. |
| A | How a task's repos are tracked | Look at the task directory; keep a list in `task.json` | Look at the task directory: every git worktree directly inside it is a member | Nothing to keep in sync. A worktree an agent adds by hand still counts. |
| B | Where agents are told to use `task-add-repo.sh` | The workspace `CLAUDE.md`; each skill | The workspace `CLAUDE.md`, written by `facto:setup-facto` | Claude Code loads `CLAUDE.md` from every parent directory, so every task session sees it, including sessions not running a skill. |
| C | `task-start` run inside a member repo | Create a workspace task; create an old-style single-repo task | Create a workspace task with that repo already added | One kind of task per workspace. |
| D | Workspace setup | Extend `facto:setup-facto`; a separate skill | Extend `facto:setup-facto`. Near its start, it explicitly asks whether this is a single-repo or a multi-repo setup. | One setup skill to remember. |
| E | Which hooks run in a workspace task | Workspace hooks only; workspace hooks plus each repo's own hooks | Workspace hooks only | The developer's hook can call a repo's own hook if wanted. |

## Notable Technical Choices

- **Workspace marker: `.facto/workspace.json`.** It sits at the workspace root. The only required field is `clone_url`, a template such as `"https://github.com/openmrs/{repo}.git"`. A template rather than an org name lets the tests point it at local bare repos, and lets non-GitHub hosts work. The workspace root may also have a `.facto/settings.json`. In workspace mode, `facto-helper.sh` reads its settings from there (for example `pr.initial_state`).
- **Workspace detection lives in one place.** `facto-helper.sh` walks up from the current directory looking for `.facto/workspace.json`. Every script and skill asks `facto-helper.sh` rather than detecting the mode itself.
- **One set of instructions per skill.** Skills loop over `facto-helper.sh task-repos`. In a single-repo task the list has one entry (the current repo), so the loop runs once and does what the skill does today. Single-repo behaviour is therefore exercised every time Facto is used in this repo.
- **The workspace scripts are separate files.** `task-start.sh`, `task-end.sh` and `task-list.sh` gain an early check: if `facto-helper.sh workspace-root` succeeds, they source `workspace-task-start.sh`, `workspace-task-end.sh` or `workspace-task-list.sh` from the same `bin/` and return. The existing single-repo code below that check is not edited. That is what keeps the single-repo tests passing without modification.
- **Task directory layout:**
  ```
  <workspace>/.facto/worktrees/<slug>/
  ├── task.json          { "slug", "branch", "index", "started_at" }
  ├── planning/          planning docs (facto-helper.sh task-dir); not committed
  ├── <repo-a>/          git worktree of <workspace>/<repo-a>, on <branch>
  └── <repo-b>/          git worktree of <workspace>/<repo-b>, on <branch>
  ```
  `index` is the lowest non-negative integer not used by any other task in the workspace. Hooks use it to compute ports. The branch name is the same in every member repo.
- **Hook interface for workspace hooks.** The hooks are `<workspace>/.facto/worktree-setup.sh` and `<workspace>/.facto/worktree-teardown.sh`.
  - `$1` is the task directory.
  - Environment variables:
    - `FACTO_TASK_DIR`
    - `FACTO_TASK_SLUG`
    - `FACTO_TASK_INDEX`
    - `FACTO_TASK_EVENT`: `start` or `add-repo` for setup, `end` for teardown
    - `FACTO_TASK_REPO`: the repo just added, on `add-repo` only
    - `FACTO_TASK_REPOS`: newline-separated member repo names
  - The setup hook runs once on `start`, then once for each `add-repo`. The teardown hook runs once on `end`, before any worktree is removed.

---

## Commits

1. `feat: teach facto-helper.sh to detect multi-repo workspaces` — mode detection plus `workspace-root`, `task-root`, `task-repos` and `task-docs-committed`; workspace-aware `task-slug`, `task-dir` and settings lookup.
2. `feat: add facto-helper.sh base-ref` — the base ref for the current repo, replacing hardcoded `main`.
3. `feat: add task-add-repo.sh for adding a repo to a workspace task` — clone if missing, create the worktree, run the hook.
4. `feat: support workspace tasks in task-start` — create the task directory, `task.json` and index; run the start hook; pre-add a member repo.
5. `feat: list workspace tasks in task-list`
6. `feat: end workspace tasks in task-end` — per-repo dirty and unpushed handling, teardown, removal.
7. `feat: make commit-or-amend and review-loop-code act on every task repo`
8. `feat: create one PR per repo in facto:pr for workspace tasks` — per-repo base, fork-on-demand, cross-links, screenshots.
9. `feat: watch CI on every task repo's PR in watch-and-fix-ci`
10. `feat: make planning skills and implement work in workspace tasks` — no doc commit in workspace mode; plan steps name their repo.
11. `feat: set up multi-repo workspaces in setup-facto`
12. `docs: document multi-repo workspaces`

---

### Step 1: Teach `facto-helper.sh` to detect multi-repo workspaces

**Goal:** `facto-helper.sh` can tell whether it is running in a standalone repo, at a workspace root, in a workspace task directory, or in a member worktree of a task. It answers the task questions correctly in each case. Single-repo answers are unchanged.

**Changes:**
- `plugins/facto/bin/facto-helper.sh`:
  - **Make `HOST_ROOT` resolution lazy.** The script currently runs `git rev-parse --show-toplevel` unconditionally at the top under `set -e`, so every subcommand fails outside a git repo. That includes a workspace root and a task directory.
  - **Add the workspace functions:**
    - `_workspace_root`: walk up from `pwd -P` (or from `--root`) until a directory with `.facto/workspace.json` is found; print it or return 1.
    - `_workspace_task_dir`: if the current directory is at or below `<ws>/.facto/worktrees/<slug>/`, print `<ws>/.facto/worktrees/<slug>`.
  - **In workspace mode, `CONFIG` becomes `<ws>/.facto/settings.json`.** It is optional; when absent, every subcommand behaves as with no config.
  - **New subcommands:**
    - `workspace-root`: print the workspace root, or exit 1 when not in a workspace.
    - `task-root`: in a workspace task, the task directory. In single-repo mode, `git rev-parse --show-toplevel`. Exit 1 at a workspace root that is not inside a task.
    - `task-repos`: print absolute paths, one per line.
      - In a workspace task: every immediate subdirectory of the task directory that is a git worktree (`git -C <dir> rev-parse --git-dir` succeeds and the top level equals `<dir>`), sorted.
      - In single-repo mode: the current toplevel.
      - An empty workspace task prints nothing and exits 0.
    - `task-docs-committed`: print `no` in a workspace task and `yes` otherwise.
  - **Changes to existing subcommands:**
    - `task-slug` in a workspace task: the task directory's basename, normalized as today. This holds from the task directory and from a member worktree, where the worktree basename is the repo name, not the slug.
    - `task-dir` in a workspace task: `<task dir>/planning`. With an explicit slug at a workspace root: `<ws>/.facto/worktrees/<slug>/planning`.
    - `current-issue` in a workspace task: exit 1, since there is no tracker.
  - **Usage text:** add the new subcommands.
- `plugins/facto/bin/tests/facto-helper.test.sh`:
  - Add a workspace fixture in `$_TMP/ws`:
    - `.facto/workspace.json`;
    - two member repos `alpha` and `beta`;
    - a task `UNKNOWN-demo` whose directory holds worktrees of both, plus `task.json`;
    - an empty task `UNKNOWN-empty`;
    - a plain non-repo subdirectory inside the task (`planning/`), to prove it is not listed.
  - Cases:
    - `workspace-root` from the ws root, the task dir, a member worktree and a member main checkout.
    - `workspace-root` from the existing standalone fixture: exits 1.
    - `task-root` from the task dir and from a member worktree: the task dir. At the ws root: exit 1.
    - `task-repos` lists exactly `alpha` and `beta`, from the task dir and from inside `beta`'s worktree.
    - `task-repos` on `UNKNOWN-empty` prints nothing.
    - `task-repos` in the standalone fixture prints its toplevel.
    - `task-slug` from the task dir and from inside the `alpha` worktree: `UNKNOWN-demo`.
    - `task-dir`: `<task dir>/planning`. `task-dir foo` at the ws root: `<ws>/.facto/worktrees/UNKNOWN-foo/planning`.
    - `task-docs-committed`: `no` in the workspace, `yes` in the standalone fixture.
    - `pr-initial-state` reads `<ws>/.facto/settings.json` when run from a member worktree.
  - Every existing case runs unchanged and passes.

**Validation:**
- [ ] `bash plugins/facto/bin/tests/facto-helper.test.sh` passes, including all pre-existing cases.
- [ ] `bash plugins/facto/bin/tests/task-start.test.sh` and `bash plugins/facto/bin/tests/task-list.test.sh` pass. They call `facto-helper.sh`.
- [ ] In this repo, `facto-helper.sh task-dir` still prints `/home/carltaylor/git/facto/.facto/worktrees/UNKNOWN-support-multirepo-environments/tasks/UNKNOWN-support-multirepo-environments`, and `facto-helper.sh task-repos` prints the worktree's toplevel.

**Commit message:**
```
feat: teach facto-helper.sh to detect multi-repo workspaces

Context:
A workspace is a plain directory of sibling repos marked by
.facto/workspace.json. A workspace task is a directory under
<ws>/.facto/worktrees/<slug>/ holding one git worktree per member repo.
facto-helper.sh is the single place that tells the modes apart, so the
scripts and skills ask it instead of detecting the mode themselves.
task-repos returns one entry in single-repo mode, so skills can loop over it
without a separate single-repo branch. HOST_ROOT is now resolved lazily
because a workspace root and a task directory are not git repos.

Verification:
Automated:
  bash plugins/facto/bin/tests/facto-helper.test.sh
Manual:
  1. In a Facto worktree, run facto-helper.sh task-dir; expect the same path as
     before this change.
```

---

### Step 2: Add `facto-helper.sh base-ref`

**Goal:** Skills and scripts get each repo's base ref from one tested subcommand, instead of hardcoding `main`.

**Changes:**
- `plugins/facto/bin/facto-helper.sh`: add `base-ref`. It prints a ref such as `origin/main` or `upstream/master` for the repo containing the current directory.
  - **Workspace mode:** use the `upstream` remote if it exists, otherwise `origin`.
  - **Single-repo mode:** always use `origin`, which is today's behaviour.
  - **Finding the default branch:** use `git symbolic-ref refs/remotes/<remote>/HEAD`. If that is unset, try `<remote>/main` and then `<remote>/master`, mirroring `_resolve_main_branch`.
  - **No network call.**
  - **Exit 1** with a message on stderr when no remote ref resolves.
- `plugins/facto/bin/tests/facto-helper.test.sh`, cases:
  - standalone repo with `origin/main`;
  - standalone repo with both `origin` and `upstream`: still `origin/main`;
  - workspace member with only `upstream` whose default is `master`: `upstream/master`;
  - workspace member with both remotes: `upstream/...`;
  - no remotes: exit 1.

**Validation:**
- [ ] `bash plugins/facto/bin/tests/facto-helper.test.sh` passes.

**Commit message:**
```
feat: add facto-helper.sh base-ref

Context:
facto:pr hardcodes main, which is wrong for repos whose default branch is
master. Workspace clones have only an upstream remote. base-ref answers
"what does this branch compare against" in one tested place: it prefers
upstream in workspace mode and keeps origin in single-repo mode, so
existing projects see no change.

Verification:
Automated:
  bash plugins/facto/bin/tests/facto-helper.test.sh
```

---

### Step 3: Add `task-add-repo.sh`

**Goal:** An agent, or the developer, can add a repo to the current workspace task with one command. The repo is cloned first if it has never been cloned.

**Changes:**
- New `plugins/facto/bin/task-add-repo.sh`. It is executable and runs as a command, not sourced, because agents call it.
  - **Usage:** `task-add-repo.sh <repo-name>`. It must run from inside a workspace task (`facto-helper.sh task-root` succeeds and `workspace-root` succeeds).
  - **Preflight:**
    - `<repo-name>` matches `^[A-Za-z0-9._-]+$`.
    - `task.json` exists in the task directory and has `branch`.
    - `<task dir>/<repo-name>` does not already exist; if it does, say it is already in the task and exit 0.
  - **Clone if missing:** if `<ws>/<repo-name>` does not exist, `git clone --origin upstream <clone_url with {repo} substituted> <ws>/<repo-name>`. If it exists but is not a git repo, error.
  - **Fetch:** `git -C <ws>/<repo-name> fetch --quiet` for `upstream` if present, otherwise `origin`.
  - **Worktree:** resolve the base with `facto-helper.sh base-ref` run inside the main checkout, then `git -C <ws>/<repo-name> worktree add --no-track -b <branch> <task dir>/<repo-name> <base>`.
    - If `<branch>` already exists in that repo, error with the branch name. Do not reuse it.
  - **Setup hook:** run `<ws>/.facto/worktree-setup.sh` with `FACTO_TASK_EVENT=add-repo` and `FACTO_TASK_REPO=<repo-name>`. A failing hook prints the same red banner as `task-start.sh` and exits 1, leaving the worktree in place.
  - **Output:** print the worktree path.
- New `plugins/facto/bin/tests/task-add-repo.test.sh`, in the style of `task-start.test.sh`:
  - **Fixture:** bare repos under `$_TMP/remotes/{alpha,beta}.git`, where `beta`'s default branch is `master`. A workspace with `clone_url` set to `file://$_TMP/remotes/{repo}.git`. A task directory with `task.json`.
  - **Cases:**
    - adding a never-cloned repo clones it with only `upstream` and creates the worktree on the task branch from `upstream/master`;
    - adding an already-cloned repo creates only the worktree;
    - adding twice is a no-op with exit 0;
    - running outside a task errors;
    - invalid names error;
    - an existing branch name errors;
    - a stub hook records its env vars and `add-repo` with the repo name is passed;
    - a failing hook exits 1 and leaves the worktree.

**Validation:**
- [ ] `bash plugins/facto/bin/tests/task-add-repo.test.sh` passes.
- [ ] `bash plugins/facto/bin/tests/facto-helper.test.sh` still passes.

**Commit message:**
```
feat: add task-add-repo.sh for adding a repo to a workspace task

Context:
In a multi-repo workspace the repos a task needs are found during the task,
not when it starts. task-add-repo.sh does every step of adding one: it
clones from the workspace's clone_url (only an upstream remote, so no fork
is created), creates the worktree on the task branch from base-ref, and
runs the workspace setup hook. It is a script rather than instructions so
the steps happen the same way every time.

Verification:
Automated:
  bash plugins/facto/bin/tests/task-add-repo.test.sh
```

---

### Step 4: Support workspace tasks in `task-start`

**Goal:** `task-start <description>` in a workspace creates an isolated workspace task and `cd`s into it. When run inside a member repo, it also adds that repo.

**Changes:**
- `plugins/facto/bin/task-start.sh`: add a check at the very top, before the git-repo preflight:
  ```bash
  if command -v facto-helper.sh >/dev/null 2>&1 && facto-helper.sh workspace-root >/dev/null 2>&1; then
    source "$(dirname "${BASH_SOURCE[0]}")/workspace-task-start.sh" "$@"; return $?
  fi
  ```
  Nothing below that check changes.
- New `plugins/facto/bin/workspace-task-start.sh`. It is sourced, so it uses the `_wts_` variable prefix and unsets on every exit path.
  - **Arguments:**
    - `<description...>`;
    - `--branch <name>`;
    - `--repo <name>`, repeatable, to pre-add repos;
    - `--issue`: errors with "not supported in workspace tasks yet" (decision 8).
  - **Slug and branch:** the same slugify and prefix inference as `task-start.sh`. Factor them into small functions in a shared file `task-naming.sh` sourced by both scripts only if this can be done without changing `task-start.sh`'s behaviour; otherwise duplicate the ~15 lines. With no issue, the slug is `UNKNOWN-<slug>`.
  - **Preflight:** `<ws>/.facto/worktrees/<slug>` must not exist.
  - **Create the task:**
    - Create the directory.
    - Compute `index`: the lowest integer ≥ 0 not present in any `<ws>/.facto/worktrees/*/task.json`.
    - Write `task.json`.
  - **Start hook:** run `<ws>/.facto/worktree-setup.sh` with `FACTO_TASK_EVENT=start`.
  - **Add repos:**
    - Run `task-add-repo.sh <name>` (from inside the new task directory) for each `--repo`.
    - If `task-start` was invoked inside a member repo's main checkout or one of its worktrees, also add that repo: the first path segment under the ws root (decision C).
  - **Finish:**
    - `cd` into the task directory.
    - Print a summary: task directory, branch, index, repos added.
    - On a hook failure, print the red banner and return 1, as `task-start.sh` does.
- New `plugins/facto/bin/tests/workspace-task-start.test.sh`. Cases:
  - from the ws root: creates the directory, `task.json` with index 0, and no repos;
  - a second task gets index 1, and after the first task's directory is removed a third gets index 0;
  - from inside a member main checkout: the task contains that repo;
  - `--repo` twice: both added;
  - `--issue`: errors and creates nothing;
  - a duplicate slug errors;
  - the hook receives `start`;
  - the caller's working directory ends in the task directory.
- `plugins/facto/bin/tests/task-start.test.sh`: unchanged, and it must pass.

**Validation:**
- [ ] `bash plugins/facto/bin/tests/workspace-task-start.test.sh` passes.
- [ ] `bash plugins/facto/bin/tests/task-start.test.sh` passes unchanged.
- [ ] Manual:
  1. In a scratch workspace (two local repos plus `.facto/workspace.json`), run `source task-start.sh try workspace`.
  2. Expect the working directory to be `<ws>/.facto/worktrees/UNKNOWN-try-workspace`, and `task.json` to exist.

**Commit message:**
```
feat: support workspace tasks in task-start

Context:
In a workspace, task-start creates <ws>/.facto/worktrees/<slug>/ with a
task.json (branch and a per-task index the hooks use for ports) and runs
the workspace setup hook. Repos are added with task-add-repo.sh, now or
later; starting inside a member repo adds that repo. The workspace code is
a separate file sourced from the top of task-start.sh, so the single-repo
code is untouched.

Verification:
Automated:
  bash plugins/facto/bin/tests/workspace-task-start.test.sh
  bash plugins/facto/bin/tests/task-start.test.sh
Manual:
  1. In a scratch workspace run `source task-start.sh try workspace`; expect
     the shell to be in <ws>/.facto/worktrees/UNKNOWN-try-workspace.
```

---

### Step 5: List workspace tasks in `task-list`

**Goal:** `task-list` anywhere in a workspace lists every workspace task with its repos and branch.

**Changes:**
- `plugins/facto/bin/task-list.sh`: the same top-of-file check, sourcing `workspace-task-list.sh`.
- New `plugins/facto/bin/workspace-task-list.sh`. For each `<ws>/.facto/worktrees/*/task.json`, sorted, print:
  ```
  Name: <slug>
    Path: <task dir>
    Branch: <branch>
    Repos: <repo-a>, <repo-b>
  ```
  Repos are found by running `facto-helper.sh task-repos` from inside each task directory. With no tasks, print `No active tasks.`
- New cases in `plugins/facto/bin/tests/task-list.test.sh`: a workspace with two tasks (one empty), listed from the ws root and from inside a member worktree. Existing cases are unchanged.

**Validation:**
- [ ] `bash plugins/facto/bin/tests/task-list.test.sh` passes.

**Commit message:**
```
feat: list workspace tasks in task-list

Context:
Workspace tasks live under <ws>/.facto/worktrees/, not inside any one repo,
so task-list in a workspace lists task directories and the repos each one
contains. Single-repo listing is unchanged.

Verification:
Automated:
  bash plugins/facto/bin/tests/task-list.test.sh
```

---

### Step 6: End workspace tasks in `task-end`

**Goal:** `task-end`, run from a workspace task directory or from one of its member worktrees, safely ends the whole task. It handles uncommitted and unpushed work in each repo, runs teardown once, removes every worktree, deletes merged branches and deletes the task directory.

**Changes:**
- `plugins/facto/bin/task-end.sh`: the same top-of-file check, sourcing `workspace-task-end.sh`. The check must come before the existing "must be in a worktree" preflight, because a task directory is not a git repo.
- New `plugins/facto/bin/workspace-task-end.sh` (sourced, `_wte_` prefix):
  1. Resolve the task directory and repos with `facto-helper.sh task-root` and `task-repos`.
  2. **For each repo, uncommitted changes:** if `git status --short` is non-empty, show it and prompt `[c]ommit / [d]iscard / [a]bort`. Unlike `task-end.sh`, there is no `[s]tash` option, because the stash stack is shared across worktrees. Abort stops before anything is removed.
  3. **For each repo, unpushed commits:** run `facto-helper.sh push-plan` inside the repo. If the action is not `nothing-to-push`, or push-plan fails (for example, no `origin` remote because the repo was never forked), list the repo. Then ask once: `Push before cleaning up? [Y/n]`. If the repo has no `origin`, say so and ask whether to continue without pushing. Never fork from here.
  4. Run `<ws>/.facto/worktree-teardown.sh` with `FACTO_TASK_EVENT=end`.
  5. **For each repo:**
     - `git -C <ws>/<repo> worktree remove --force <task dir>/<repo>`.
     - Delete the branch if it is merged into `facto-helper.sh base-ref`, or has a merged PR (the same `gh pr list --head` check as `task-end.sh`, run in that repo). Otherwise report it as kept.
  6. `rm -rf` the task directory. This includes `planning/` (decision 2). Print that the planning docs were deleted.
  7. `cd` to the ws root.
- New `plugins/facto/bin/tests/workspace-task-end.test.sh`. Prompts are answered by piping input. Cases:
  - a clean two-repo task with no commits: both worktrees removed, task directory gone, working directory at ws root, teardown hook received `end`;
  - a dirty repo with answer `a`: nothing removed;
  - a dirty repo with answer `d`: changes discarded and the task removed;
  - a commit ahead with no `origin`: prompts to continue without pushing;
  - run from inside a member worktree: the same result as from the task directory.

**Validation:**
- [ ] `bash plugins/facto/bin/tests/workspace-task-end.test.sh` passes.
- [ ] All other `plugins/facto/bin/tests/*.test.sh` pass.

**Commit message:**
```
feat: end workspace tasks in task-end

Context:
Ending a workspace task has to check every member repo for uncommitted and
unpushed work before anything is removed, run the workspace teardown hook
once, then remove each worktree and the task directory. Planning docs live
in the task directory and are deleted with it, by design. The stash option
is left out here because the stash stack is shared with every other
worktree of the repo.

Verification:
Automated:
  bash plugins/facto/bin/tests/workspace-task-end.test.sh
Manual:
  1. In a scratch workspace, start a task, add two repos, run
     `source task-end.sh`; expect both worktrees gone from
     `git worktree list` in each repo and the task directory deleted.
```

---

### Step 7: Make `commit-or-amend` and `review-loop-code` act on every task repo

**Goal:** In a workspace task, committing and reviewing cover every member repo with changes. In a single repo, they behave as today.

**Changes:**
- `plugins/facto/skills/commit-or-amend/SKILL.md`:
  - **Input:** the base ref defaults to `facto-helper.sh base-ref`, run in the repo, instead of "infer, e.g. `main`".
  - **New Phase 0:** get `REPOS="$(facto-helper.sh task-repos)"`. Run Phases 1–5 once per repo that has changes, using `git -C <repo>` for every git command, or running them from inside the repo. Repos with a clean tree are skipped.
  - **New-commit messages across repos:** a net-new change that spans repos gets one commit per repo, with the same subject and a body noting the sibling repos.
  - **Single-repo case:** with one entry in `task-repos`, the procedure is exactly today's.
- `plugins/facto/skills/review-loop-code/SKILL.md`:
  - **Input:** for each repo in `task-repos`, the base ref and `git log <base>..HEAD`.
  - **Phase 1:** the reviewer gets the diff of every member repo that has commits, labelled by repo.
  - **Feedback items:** each names its repo as well as its file.
  - **Fixes:** fixes go through `facto:commit-or-amend`, which now handles several repos.
- `plugins/facto/skills/review-loop-code/tests/skill-structure.test.sh`: add assertions that the skill references `facto-helper.sh task-repos` and `facto-helper.sh base-ref`, and that no bare `git diff main` appears.

**Validation:**
- [ ] `bash plugins/facto/skills/review-loop-code/tests/skill-structure.test.sh` passes.
- [ ] Manual, using `fi-task-test` (DEVELOPMENT.md §4.1) so the in-progress skills are active:
  1. In a scratch workspace task with two repos, edit one file in each.
  2. Run `/facto:commit-or-amend`.
  3. Expect one new commit in each repo and none elsewhere.
  4. Run the same in this repo with one edited file; expect exactly today's behaviour.

**Commit message:**
```
feat: make commit-or-amend and review-loop-code act on every task repo

Context:
A workspace task's changes are spread over several repos. Both skills now
loop over facto-helper.sh task-repos and take each repo's base from
facto-helper.sh base-ref. In a single repo that list has one entry, so the
skills follow one set of instructions in both modes rather than two.

Verification:
Automated:
  bash plugins/facto/skills/review-loop-code/tests/skill-structure.test.sh
Manual:
  1. In a two-repo workspace task with an edit in each repo, run
     /facto:commit-or-amend; expect one commit in each repo.
```

---

### Step 8: Create one PR per repo in `facto:pr` for workspace tasks

**Goal:** `/facto:pr` in a workspace task pushes and opens or updates a PR in each member repo that has commits ahead of its base, and links the PRs to each other. A repo with no fork gets one only after the developer agrees. Single-repo behaviour is unchanged, apart from `main` no longer being hardcoded.

**Changes:**
- `plugins/facto/skills/pr/SKILL.md`:
  - **Phase 1:**
    - Replace `main` with `BASE="$(facto-helper.sh base-ref)"` in every command: `git log`, `git diff`, `rev-list`, `merge-base`, and the `commit-or-amend` base.
    - Wrap the gather command in a loop over `facto-helper.sh task-repos`, still one Bash call, with a `---REPO <path>---` separator.
    - Repos with no commits ahead and a clean tree are dropped from the rest of the run.
  - **Phase 2:** unchanged for single-repo. In a workspace task the branch always exists, because `task-add-repo.sh` created it.
  - **Phase 4 (screenshots):** when `facto-helper.sh task-docs-committed` prints `no`:
    - save to `$(facto-helper.sh task-dir)/screenshots`;
    - do not commit them, since they would otherwise go into the upstream repo;
    - use the placeholder form of the Screenshots section, listing the local file paths and keeping the unchecked "Attach screenshots before merging" item.
  - **Phase 5, per repo:**
    - If `git remote get-url origin` fails, ask: "`<repo>` has no fork yet. Fork `<upstream slug>` to your account and push there?"
    - On yes: `gh repo fork <upstream slug> --clone=false --remote=false`, then `git remote add origin <fork url>` and `git fetch origin`.
    - On no: skip that repo's push and PR, and report it.
    - Then run push-plan and its command, as today.
  - **Phase 6, per repo:**
    - **`gh` commands:** when an `upstream` remote exists in workspace mode, every `gh pr` command passes `--repo <upstream slug>` (and `gh pr create` also passes `--head <fork owner>:<branch>`), so the PR targets the upstream repo.
    - **Linking the PRs:** after all PRs exist, if there is more than one, add or refresh a `## Related PRs` section in each body listing the others' URLs. This is a targeted edit consistent with the never-regenerate rule.
    - **Single repo:** single-repo runs never add this section.
  - **Phase 7:** report one line per repo, with its PR URL or why it was skipped.
- `plugins/facto/skills/pr/tests/skill-structure.test.sh`: add assertions:
  - no `main..HEAD`, `main...HEAD` or `merge-base main` remains;
  - `facto-helper.sh base-ref` and `facto-helper.sh task-repos` are referenced;
  - the fork step says to ask first;
  - the Related PRs edit is described as a targeted edit.

  The existing assertions keep passing.

**Validation:**
- [ ] `bash plugins/facto/skills/pr/tests/skill-structure.test.sh` passes.
- [ ] Manual, with `fi-task-test`:
  1. Create two throwaway repos on the developer's GitHub account: one to act as "upstream" under an org or second account the developer controls, and one that has no fork yet. Point a scratch workspace's `clone_url` at them.
  2. Start a task, add both repos, and make one commit in each.
  3. Run `/facto:pr`. Expect a fork prompt for the repo with no fork, then two PRs, each with a Related PRs section linking the other.
  4. Delete the throwaway repos afterwards.
  5. Run `/facto:pr` on a single-repo Facto branch; expect today's behaviour.

**Commit message:**
```
feat: create one PR per repo in facto:pr for workspace tasks

Context:
A workspace task gets one PR per changed repo, cross-linked under Related
PRs. Workspace clones start with only an upstream remote, so the first PR
for a repo asks before forking it to the developer's account. PRs are
opened against upstream explicitly with --repo/--head. Screenshots stay in
the task directory instead of being committed to an upstream repo. main is
no longer hardcoded; each repo's base comes from facto-helper.sh base-ref.

Verification:
Automated:
  bash plugins/facto/skills/pr/tests/skill-structure.test.sh
Manual:
  1. In a two-repo workspace task with a commit in each repo, run /facto:pr;
     expect a fork prompt for an unforked repo, then two cross-linked PRs.
```

---

### Step 9: Watch CI on every task repo's PR in `watch-and-fix-ci`

**Goal:** `/facto:watch-and-fix-ci` in a workspace task watches and fixes CI for each member repo's open PR.

**Changes:**
- `plugins/facto/skills/watch-and-fix-ci/SKILL.md`:
  - **Finding the PRs:** for each repo in `facto-helper.sh task-repos`, find its open PR with `gh pr view`, passing `--repo <upstream slug>` when an `upstream` remote exists.
  - **Running the loop:** run the existing watch/fix loop per PR, with git and test commands run inside that repo.
  - **Fixes:** fixes go through `facto:iterate` / `facto:pr` as today.
  - **Max-cycle cap:** applies per PR.
  - **Report:** one line per PR.

**Validation:**
- [ ] Manual, with `fi-task-test`, on the throwaway setup from Step 8: break a check in one repo and run `/facto:watch-and-fix-ci`. Expect it to fix that repo and leave the other alone.

**Commit message:**
```
feat: watch CI on every task repo's PR in watch-and-fix-ci

Context:
A workspace task can have one PR per repo, so the skill now loops over
facto-helper.sh task-repos and runs its existing watch/fix cycle for each
open PR. A single repo has one entry, so its behaviour is unchanged.

Verification:
Manual:
  1. In a two-repo workspace task with a failing check in one PR, run
     /facto:watch-and-fix-ci; expect only that repo to be fixed.
```

---

### Step 10: Make the planning skills and `implement` work in workspace tasks

**Goal:** Planning docs in a workspace task are written to the task's `planning/` directory and not committed. Implementation plans say which repo each step changes, and `facto:implement` runs each step's commands in that repo.

**Changes:**
- **`plan-product`, `plan-design` and `plan-architecture`:** in each `SKILL.md` under `plugins/facto/skills/` and in `plugins/facto/skills/plan-implementation/SKILL.md`, wherever the skill commits its accepted doc, add a check first: if `facto-helper.sh task-docs-committed` prints `no`, skip the commit and tell the developer the doc is in the task directory and will be deleted when the task ends.
- **`setup-design` and `ref-design-system`:** check them for the same commit step; if present, apply the same check.
- **`plugins/facto/skills/plan-implementation/SKILL.md`:**
  - **Phase 2:** in a workspace task, analyze each repo in `task-repos`.
  - **Phase 3:** if the work needs a repo that is not in the task yet, add it with `task-add-repo.sh` as the workspace `CLAUDE.md` instructs, before analyzing it.
  - **Plan principles:** in a workspace task, every step names its repo, or repos when a step must change two repos together to keep the system working. Validation commands are given per repo. The merge order of the per-repo PRs is stated in the plan.
- **`plugins/facto/skills/plan-implementation/plan-template.md`:**
  - add an optional `**Repo(s):**` line to the step format;
  - add a "Merge order" line under Commits, used only in workspace tasks.
- **`plugins/facto/skills/implement/SKILL.md`:**
  - **Starting state:** "Confirm the starting state" checks `git status` in every repo in `task-repos`.
  - **Each step:** runs in the repos named on its `Repo(s):` line.
  - **Committing:** `facto:commit-or-amend` is passed the step's repos.
  - **Plan base:** the plan's base is per repo, from `facto-helper.sh base-ref`.

**Validation:**
- [ ] All `plugins/facto/skills/*/tests/*.test.sh` pass.
- [ ] Manual, with `fi-task-test`:
  1. In a scratch two-repo workspace task, run `/facto:plan-implementation` on a small change that touches both repos.
  2. Expect the plan in `<task dir>/planning/implementation-plan.md`, steps with `Repo(s):` lines, and no commit.
  3. Run `/facto:implement` on it; expect each step's commit in the named repo.
  4. In this repo, run `/facto:plan-implementation` on a trivial change; expect the plan committed under `tasks/` as today.

**Commit message:**
```
feat: make planning skills and implement work in workspace tasks

Context:
Workspace planning docs live in the task directory and are deleted with it,
so the planning skills skip their commit when facto-helper.sh
task-docs-committed says no. Plans for workspace tasks name the repo each
step changes and the order the per-repo PRs should merge, and implement
runs each step in its named repo.

Verification:
Manual:
  1. In a two-repo workspace task, run /facto:plan-implementation; expect
     <task dir>/planning/implementation-plan.md with Repo(s) lines and no
     commit.
```

---

### Step 11: Set up multi-repo workspaces in `setup-facto`

**Goal:** `/facto:setup-facto` asks near the start whether this is a single-repo or a multi-repo setup. For a multi-repo setup, it configures the current directory as a workspace.

**Changes:**
- **`plugins/facto/skills/setup-facto/SKILL.md`:**
  - **New Phase 0, "Single-repo or multi-repo?":**
    - Ask: "Is this a single-repo project, or a multi-repo workspace (a directory of sibling repos where one task can span several of them)?"
    - Show what was detected as a hint: whether the current directory is a git repo, and how many immediate subdirectories are git repos.
    - Always ask; never decide from detection alone.
  - **Phases 1–2 (PATH):** run for both answers. The PATH block is unchanged; `task-add-repo.sh` is a plain command on the same `bin/` PATH, so it needs no alias.
  - **Single-repo:** Phases 3–5 as today.
  - **Multi-repo, new Phase W in place of Phases 3–4:**
    - **W1.** Ask for the clone URL template, suggesting `https://github.com/<org>/{repo}.git` from the `upstream` (or `origin`) remote of an existing member repo. Write `.facto/workspace.json` with `jq`, merging into an existing file and never overwriting other keys.
    - **W2.** Ask the draft/open question from Phase 3c. If the answer is draft, write `.pr.initial_state` to `<ws>/.facto/settings.json`. Skip the tracker question, since workspace tasks have no tracker yet (decision 8).
    - **W3.** Append a Facto section to `<ws>/CLAUDE.md`, guarded by a sentinel comment `<!-- facto:workspace -->` so re-runs do not duplicate it. The section says:
      - each task directory under `.facto/worktrees/` is an isolated workspace task;
      - add a repo to the current task with `task-add-repo.sh <repo>`, run from the task directory;
      - never `git clone` or `git worktree add` directly;
      - never push to or fork a repo outside `/facto:pr`.
    - **W4.** Offer stub `<ws>/.facto/worktree-setup.sh` and `worktree-teardown.sh`. The stubs document every `FACTO_TASK_*` variable and the `start`/`add-repo`/`end` events, and include a commented example of deriving ports from `FACTO_TASK_INDEX`.
  - **Phase 5:** for a workspace, verify with `facto-helper.sh workspace-root` run in the directory, and report the files written.
  - **Front-matter `description`:** mention workspaces.

**Validation:**
- [ ] Manual, with `fi-task-test`:
  1. Run `/facto:setup-facto` in a scratch directory containing two git repos and answer "multi-repo". Expect `.facto/workspace.json`, a `CLAUDE.md` with one Facto section, and the stub hooks.
  2. Re-run it; expect no duplicate section.
  3. Run it in a scratch single repo and answer "single-repo"; expect today's flow.

**Commit message:**
```
feat: set up multi-repo workspaces in setup-facto

Context:
setup-facto now asks up front whether it is configuring a single repo or a
multi-repo workspace. For a workspace it writes .facto/workspace.json
(clone_url template), adds the task-add-repo.sh instructions to the
workspace CLAUDE.md, which Claude Code loads in every task session below
it, and offers hook stubs documenting the FACTO_TASK_* variables.

Verification:
Manual:
  1. Run /facto:setup-facto in a directory of two repos, answer multi-repo;
     expect workspace.json, one CLAUDE.md section, and hook stubs.
```

---

### Step 12: Document multi-repo workspaces

**Goal:** README.md explains workspaces for users, and DEVELOPMENT.md records the design rules for contributors.

**Changes:**
- **`README.md`**, a new subsection under "5-1 - Worktree management: `task-*` shell scripts" that covers:
  - what a workspace is;
  - the task directory layout;
  - `task-start` / `task-add-repo.sh` / `task-list` / `task-end` in a workspace;
  - that planning docs are deleted with the task;
  - the hook interface (`FACTO_TASK_*` and events);
  - that workspace tasks have no tracker yet.
- **`DEVELOPMENT.md`:** a short design note.
  - Skills loop over `facto-helper.sh task-repos` instead of having separate single-repo and workspace instructions.
  - Mode detection happens only in `facto-helper.sh`.
  - Worktrees must be real directories inside the task directory, never symlinks, because Claude Code refuses edits through a symlink that leaves the working directory and Grep/Glob do not follow it (tested 2026-12-07, Claude Code 2.1.339).

**Validation:**
- [ ] Read both sections back and check every command named in them against the scripts.

**Commit message:**
```
docs: document multi-repo workspaces

Context:
Explains workspace tasks, task-add-repo.sh and the workspace hook interface
for users, and records for contributors why skills loop over task-repos and
why worktrees are never symlinked into a task directory.
```

---

## Verification Coverage

| Domain | Expertise | Criterion | Verification |
|---|---|---|---|
| Bash and `git worktree` scripting | high | A task can contain one or more repos, each in its own worktree on the task's branch | automated (Steps 3, 4) |
| Bash and `git worktree` scripting | high | Repos can be added during a task, cloning them first if needed | automated (Step 3) |
| Bash and `git worktree` scripting | high | Ending a task protects uncommitted and unpushed work in every repo, then removes everything | automated (Step 6) |
| Bash, `facto-helper.sh` | high | Single-repo projects behave exactly as today | automated (all existing suites unchanged) plus manual checks in Steps 7, 8, 10, 11 |
| Bash, `facto-helper.sh` | high | Each workspace task gets a unique index for its hooks to derive ports from | automated (Step 4) |
| Claude Code skill prompts that loop over repos | medium | Commit, review, PR, CI and implement act on every repo in the task | manual-described (Steps 7–10) |
| `gh` cross-fork PR creation | medium | One PR per changed repo, cross-linked; forks only after asking | manual-described (Step 8) |
| Claude Code working-directory permissions | high (tested) | Agents can edit and search every repo from the task directory | automated in effect (tested 2026-12-07); the layout keeps real directories |
| The developer's OpenMRS hook (outside Facto) | low | A frontend task runs against its own backend, unaffected by another task's backend changes | manual-described (Test Plan), and outside this repo |

## Risks

- **Skills following a per-repo loop reliably (medium).** Skill instructions are prose. An agent may run a command in the wrong repo or skip one. Mitigations: `task-repos` and `base-ref` are tested scripts; structural tests guard the key instructions; manual checks run in a real two-repo task.
- **Cross-fork PR creation with `gh` (medium).** `--repo`/`--head` handling and `gh repo fork` behaviour need checking against real repos. The Step 8 manual check uses throwaway repos, never `openmrs/`.
- **The developer's OpenMRS hook is low-expertise and outside Facto.** Running a backend per task from the `nightly` images on per-task ports is the developer's hook to write. Facto only supplies `FACTO_TASK_INDEX` and the events.
  - Measured on 2026-12-07: two frontend dev servers peaked at 4.7 GB together on a 30 GB machine. The backend containers were not measured.
  - The `openmrs-esm-core` dev server logged `Listening at http://localhost:8094` although `--port 8090` was passed. The hook's port handling needs testing.
- **Planning docs are deleted at `task-end`.** This was chosen deliberately. `task-end` prints that they were deleted, so the deletion is not silent.
- **Stale worktree entries.** If a task directory is deleted by hand instead of with `task-end`, each member repo keeps a stale worktree entry until `git worktree prune`. `task-end` is the supported way to end a task.

## Test Plan

- [ ] All script suites pass: `for t in plugins/facto/bin/tests/*.test.sh; do bash "$t" || echo "FAILED: $t"; done`
- [ ] All skill structure suites pass: `for t in plugins/facto/skills/*/tests/*.test.sh; do bash "$t" || echo "FAILED: $t"; done`
- [ ] There is no linter, type checker, build or CI in this repo.
- [ ] Manual verification, using `fi-task-test` so the in-progress skills are active:
  - [ ] **Single-repo regression.** In this repo, run `task-start`, a trivial change, `/facto:commit-or-amend`, `/facto:pr` (as a draft, then close it) and `task-end`. Everything behaves as before this change.
  - [ ] **Workspace end to end, in a scratch workspace with throwaway GitHub repos:**
    1. `/facto:setup-facto`, answering multi-repo;
    2. `task-start`;
    3. an agent adds two repos with `task-add-repo.sh` during planning;
    4. `/facto:implement` commits in both repos;
    5. `/facto:pr` asks to fork, then creates two cross-linked PRs;
    6. `task-end` removes both worktrees and the task directory.
  - [ ] **Two tasks at once in the scratch workspace.** Each task's hook receives a different `FACTO_TASK_INDEX`. A file changed in task 1's repo is not visible in task 2's worktree of the same repo.
  - [ ] **In `/home/carltaylor/git/openmrs`, after the developer writes their hook:** start a frontend-only task and a task containing `openmrs-core`. Confirm each runs its own backend and that the frontend task's backend does not contain the `openmrs-core` task's changes.

## Flags

- [ ] JIRA tracker support, and JIRA keys in slugs, are out of scope (decision 8). JIRA often has a separate issue per repo, so this needs its own design.
- [ ] `/home/carltaylor/git/openmrs/openmrs-esm-core/CLAUDE.local.md` gives `yarn start --backend http://localhost` as the dev-server command. That command fails with "Could not find project to run … specify --sources". This is outside this repo; noted for the developer.
