# Facto

This is the user guide for Facto, an experimental agentic software development setup that aspires to become a "software factory."

Facto is a set of composable Claude Code skills and shell scripts that guide agents through development. The goal is to learn how far customizing a harness like Claude Code can be pushed to build high-quality software with minimal human intervention.

*Working on Facto itself, not just using it? See [DEVELOPMENT.md](DEVELOPMENT.md).*

### Contents

1. [Who is Facto for?](#1---who-is-facto-for)
1. [Features](#2---features)
1. [What does usage look like?](#3---what-does-usage-look-like)
1. [Setup](#4---setup)
1. [Full reference](#5---full-reference)

## 1 - Who is Facto for?

Mainly, me, [Carl](https://www.linkedin.com/in/carl-taylor-high-fives/) :). This is the personal Claude Code setup I've been building and using. I'm making it public to share with friends, get feedback and suggestions, and have discussions as we all learn what works well.

But if anyone else wants to use or fork it, go ahead! This setup is best for people who:
1. are working on an ongoing project, not trying to one-shot something
1. want agents to do as much as possible independently, while still having the ability to make important calls and verify code quality, and
1. prefer organization, consistency and thoroughness in their workflow.

Just note...

### THIS IS AN EXPERIMENTAL WORK IN PROGRESS!

Many aspects are working well for me, but there's a lot that can be improved still. Many aspects are unpolished or could be optimized better, and several bits are experiments I'm just playing around with.

## 2 - Features
1. **Agent-driven product, design and engineering planning, including Figma-like design mocks** - to let you dial in what you want up-front and reduce expensive iteration time later
1. **Implementation loops that build and verify before completing** - so you don't need to babysit execution
1. **Clear, consistent, reviewable PRs** - so you can verify code quality and actually understand what your agents are building
1. **Worktree management with customizable setup/teardown** - for parallelizing local agents with isolated databases, servers, ports, etc.
1. **Issue tracker integration — GitHub Issues & Projects, or Linear** - to let you file rich, actionable issues with just a few words, and to empower agents to automatically pick up work and track their progress
1. **Built as composable skills to be used within Claude Code** - so you can pick and choose what to use when, and integrate with other systems
1. ... and more

## 3 - What does usage look like?
Facto is built around a simple high-level workflow fairly common to skill development libraries:

1. **Create GitHub issue(s)** — optional, but can help your organization and enable agents automatically grabbing work to do.
1. **Start a task** — in a terminal, run `task-start` to create a git worktree and branch. This is also optional, but helps isolate the work so multiple tasks can run in parallel.
1. **Build** — open Claude Code and run one or more `/facto:*` skills to go from requirements to a merged PR. The skills handle planning, implementation, and validation. They do the vast majority of work independently, but will ask the developer questions in batches at some key points in the process.
1. **Review** — review the PR on GitHub and merge when happy.
1. **End the task** — run `task-end` to clean up the worktree and (if merged) delete the branch.

Some example workflows:

**Creating a new worktree for a GitHub Issue:**
1. `task-start --issue 123` - create a new worktree with isolated server, database, etc
2. Run `/facto:` commands -- they'll automatically pull context from the issue
3. `task-end` - clean up worktree and resources

**Creating a bug report with automatically-added repro steps and context:**
1. `/facto:observe The image processing is timing out when I try to save a new profile image`

**Fixing a bug (works 100% independently from repro to PR with green CI):**
1. `/facto:fix-bug`

**Building a new feature:**

This one will be getting wrapped in a single skill soon :)
1. `/facto:plan-product`
1. `/facto:plan-design`
1. `/facto:plan-implementation`
1. `/facto:implement`
1. `/facto:watch-and-fix-ci`

## 4 - Setup

Facto is packaged as a Claude Code plugin in this repo, but isn't yet distributed on any marketplaces, so you'll need to clone this repo to try it out.

**Prerequisites**
- Linux, OSX, or WSL
- [Claude Code](https://code.claude.com), installed and authenticated
- `git`, and the [`gh` CLI](https://cli.github.com) (authenticated via `gh auth login`) — used by the PR and Issues skills

**1. Clone the Facto repo**

```bash
git clone https://github.com/carllelandtaylor/facto.git
```

**2. Install `facto` as a local plugin via symlink**

Create a symlink from your personal Claude `skills` directory to the Facto plugin in the repo you checked out. (It's weird that you put local plugins in the `skills` dir but [that's how it works](https://code.claude.com/docs/en/plugins#develop-a-plugin-in-your-skills-directory).)
```bash
cd facto    # the directory the clone created
mkdir -p ~/.claude/skills
ln -s "$(pwd)/plugins/facto" ~/.claude/skills/facto
```
Because it's a symlink, edits in the repo go live everywhere immediately. Start a new Claude Code session (or run `/reload-plugins`) to pick it up.

**3. Configure Facto in your project with `/facto:setup-facto`**

Open Claude Code in the project you're building and run `/facto:setup-facto`. This will:
1. add worktree management commands (`task-start`, `task-list`, `task-cd`, `task-end`) to your shell profile
1. optionally wire up your issue tracker — GitHub Issues + a Project board, or Linear, and
1. optionally help you set up custom worktree setup and teardown hooks to ensure each worktree has a fresh environment and doesn't collide with the others.

**Setup is now complete!**

---
## 5 - Full reference

There are a lot of skills and commands in Facto, so here's a full reference.

Facto is built around a simple high-level workflow:

1. **Create GitHub issue(s)** — optional, but can help your organization and enable agents automatically grabbing work to do.
1. **Start a task** — in a terminal, run `task-start` to create a git worktree and branch. This is also optional, but helps isolate the work so multiple tasks can run in parallel.
1. **Build** — open Claude Code and use the `/facto:*` skills to go from requirements to a merged PR. The skills handle planning, implementation, and validation.
1. **Review** — review the PR on GitHub and merge when happy.
1. **End the task** — run `task-end` to clean up the worktree and (if merged) delete the branch.

### 5-1 - Worktree management: `task-*` shell scripts

Facto makes it easy to work on multiple unrelated tasks in parallel on one machine via git worktrees. Without Facto, creating worktrees manually isn't hard -- but setting each worktree up so each has its own server, database, port selections, etc. can be. Facto provides a framework for automating isolated worktree setup and teardown.

#### Worktree management commands

These are shell scripts that get added to your `PATH` during `/facto:setup-facto`:

- `task-start` — creates a new branch and worktree, and runs your project's optional custom worktree setup script.
    - `task-start --issue <number|url>` — creates the branch and worktree name based on the issue's contents, which also enables facto skills to automatically update the issue's status as they work. On a Linear repo the form is `task-start --issue <IDENTIFIER> <description words>` (e.g. `--issue SIO-9 create app switcher`), because Linear cannot be read from a shell script.
    - `task-start --branch <branch-name>` — uses that branch name verbatim, and recovers the issue identifier from it. This is the normal way to start a Linear task: copy the branch name from the Linear issue and paste it.
    - `task-start <conversational description>` — creates the branch and worktree name based on your description.
- `task-list` — lists all active task worktrees with their path and branch.
- `task-cd` — shows the main checkout and every task worktree; move with Up/Down (or `k`/`j`), press Enter to `cd` there, `q` or Esc to cancel. `task-cd <name>` goes straight to the one task whose name contains `<name>`.
- `task-end` — checks for uncommitted changes and resolves with you how to handle them, removes the worktree, and deletes the branch if its PR has merged.

#### Choosing an issue tracker

Facto works against **one tracker per repo**, chosen by `tracker.type` in your project's `.facto/settings.json`. `/facto:setup-facto` writes this for you; the shapes are shown here for reference. Pull requests are GitHub PRs either way — only issue tracking varies.

**GitHub Issues + a Project board** (`"type": "github-issues"`) — lifecycle state lives in the Project's single-select `Status` field:

```json
{
  "tracker": {
    "type": "github-issues",
    "repo": "owner/repo",
    "project": { "owner": "owner", "number": 1, "name": "Roadmap" },
    "status_field": "Status",
    "status_values": { "backlog": "Backlog", "in_progress": "In progress", "in_review": "In review", "in_test": "In test", "done": "Done" },
    "branch_issue_pattern": "^[a-z]+/(?<issue>[0-9]+)-",
    "pr_link_format": "Resolves #{issue}"
  }
}
```

**Linear** (`"type": "linear"`) — lifecycle state lives in the team's workflow states, so there is no project board or status field:

```json
{
  "tracker": {
    "type": "linear",
    "workspace": "your-workspace",
    "team": "Your Team",
    "team_key": "TEAM",
    "branch_prefix": "your-linear-username",
    "status_values": { "backlog": "Backlog", "in_progress": "In Progress", "in_review": "In Review", "in_test": "Done", "done": "Done" },
    "promote_from_status_types": ["backlog", "unstarted"],
    "branch_issue_pattern": "^[^/]+/(?<issue>[a-z][a-z0-9]*-[0-9]+)-",
    "pr_link_format": "Fixes {issue}"
  }
}
```

Two things to know before choosing Linear:

- **Linear is reached through its MCP server**, which only agents can call. Add it with `claude mcp add --transport http --scope project linear https://mcp.linear.app/mcp` and authenticate via `/mcp`. Shell scripts cannot reach it, which is why `task-start` takes the issue identity from you rather than fetching it, and does not set the issue's state — the first skill to pick the task up does that.
- **`/facto:observe` is GitHub-only** in this release. It stops with an error on a Linear repo rather than running partially.

Facto has five lifecycle states, and your tracker may not have a counterpart for each. `status_values` maps Facto's keys onto whatever states actually exist, and more than one key may point at the same state — no Linear team has an equivalent of Facto's *In test*, for instance. `/facto:setup-facto` enumerates your team's real states and asks how to map the gaps.

#### Draft or open PRs

By default, `/facto:pr` opens the PRs it creates. To have it create them as drafts instead, add a top-level `pr` key to your project's `.facto/settings.json` (`/facto:setup-facto` asks about this):

```json
{
  "pr": { "initial_state": "draft" }
}
```

`initial_state` is `"draft"` or `"open"`; leaving the key out means open. The setting only applies when `/facto:pr` creates a PR — updating or reopening a PR never changes whether it is a draft.

#### Customizing worktree setup/teardown for isolation and resource management

When you run `/facto:setup-facto` in your project, it will help you set up some Facto settings and optionally create your custom setup and teardown scripts:

- `<project repo>/.facto/worktree-setup.sh` — runs after `task-start` creates the worktree (e.g. install deps, copy `.env`, run migrations, start services).
- `<project repo>/.facto/worktree-teardown.sh` — runs before `task-end` removes the worktree (e.g. stop services, free ports).

What you put in your setup/teardown scripts will depend on your project, but could include things like:
* setting environment variables to establish unique port numbers for worktree servers to run on
* making a dev database clone just for this worktree so migrations and data changes are isolated

#### Multi-repo workspaces

Some work spans several repos that are checked out side by side, such as an app and the libraries it depends on. A **workspace** is the directory that holds those sibling repos. It is marked by a `.facto/workspace.json` file at its root, whose only required field is `clone_url`: a template such as `"https://github.com/<org>/{repo}.git"`, where `{repo}` stands for a repo name. It is used to clone a repo that is not in the workspace yet. The workspace root can also have its own `.facto/settings.json` (for example for the `pr` setting above), and its own `.facto/worktree-setup.sh` and `.facto/worktree-teardown.sh` hooks. Run `/facto:setup-facto` in the workspace directory and choose the multi-repo setup to create these; this section only describes how the commands behave once a workspace exists. A single-repo project is unaffected: nothing changes there unless a `.facto/workspace.json` exists in the current directory or one of its parents.

In a workspace, a task is a directory with one git worktree per repo the task touches, all on the same branch name:

```
<workspace>/.facto/worktrees/<slug>/
├── task.json          { "slug", "branch", "index", "started_at" }
├── planning/          planning docs; not committed
├── <repo-a>/          git worktree of <workspace>/<repo-a>
└── <repo-b>/          git worktree of <workspace>/<repo-b>
```

Start Claude Code in the task directory. The repos in a task are the worktrees directly inside it, so a worktree added by hand also counts. `index` is the lowest non-negative integer not used by another task in the workspace; hooks can use it to choose ports.

The `task-*` commands behave as follows in a workspace:

- `task-start <description>` or `task-start --branch <branch-name>` creates the task directory and its `task.json`, then runs the setup hook. Add `--repo <name>` (repeatable) to add repos right away. If you run it from inside a member repo, that repo is added automatically. A new repo is cloned into the workspace with only an `upstream` remote, and its worktree branches from `upstream/<default branch>` (or `origin/<default branch>` when there is no `upstream`). `--issue <KEY>` names the task after its issue, and `--issues <KEY> <KEY>...` after several. Upper-case keys typed at the start of the description count the same. `task-start --issues TRUNK-6915 BED-44 visit validation` creates `trunk-6915_bed-44_visit-validation` on branch `feat/trunk-6915_bed-44_visit-validation`. The keys are for naming only: workspace tasks have no tracker yet, so Facto does not read or update the issues. A task with no key is named `UNKNOWN-<description>`.
- `task-add-repo.sh <repo-name>` adds a repo to the current task, cloning it first if needed, and runs the setup hook again. Run it from the task directory or any repo in it. Repos are normally added during the task, as planning shows which ones are involved, so agents call this script themselves (`/facto:setup-facto` tells them so in the workspace `CLAUDE.md`). By default the repo gets a new branch named after the task, started from the default base. Two options change that:
  - `--base <ref>` starts the new branch from another remote branch, such as `upstream/2.9.x` (or just `2.9.x`). It also records that ref as the branch's base, so `/facto:pr` compares against it and opens the PR against it. On a repo already in the task, `--base` only records the base, for after the branch has been moved onto a different base.
  - `--branch <name>` checks out an existing branch instead: a local branch, or `origin/<name>` or `upstream/<name>`. Every task sees the same branches of a repo, and a branch can be checked out in only one worktree, so it refuses a branch another task already has.
- `task-list` lists every task in the workspace with its path, branch, and repos.
- `task-cd` lists the workspace root and every task, and `cd`s to the one you pick.
- `task-end` checks every repo in the task for uncommitted changes and for unpushed commits, and removes nothing until all of them are resolved. It offers to commit or discard uncommitted changes, but has no stash option. It then runs the teardown hook, removes every worktree, deletes each repo's branch if it has merged, and deletes the task directory. That includes `planning/`, so planning docs do not survive the task.

`/facto:pr` opens one PR per repo that has changes, each linking the others.

##### Workspace hooks

In a workspace task only the workspace's `.facto/worktree-setup.sh` and `.facto/worktree-teardown.sh` run; a member repo's own hooks do not, although a workspace hook can call one. Each hook is run as `bash <hook> <task-directory>` with these environment variables:

- `FACTO_TASK_DIR` — the task directory (also `$1`).
- `FACTO_TASK_SLUG` — the task directory's name.
- `FACTO_TASK_INDEX` — the task's index.
- `FACTO_TASK_EVENT` — `start` or `add-repo` for the setup hook, `end` for the teardown hook.
- `FACTO_TASK_REPO` — the repo just added; set only when the event is `add-repo`.
- `FACTO_TASK_REPOS` — the names of the repos in the task, one per line. It is empty on `start`, because no repos have been added yet.

The setup hook runs once on `start` (before any repo is added), then once for each repo added. The teardown hook runs once on `end`, before any worktree is removed.

### 5-2 - Task execution: `/facto:*` skills
Once you're in an isolated worktree, or if you're only working on a single task per repo, use the `/facto:*` skills to do the work.

Facto skills fall into two categories (some skills are both):
* **procedure skill:** An ordered sequence of phases to follow start-to-finish — invoke them directly with /<skill> like you're running a command.
* **reference skill:** A set of independent how-tos with no required order — should be picked up automatically by agents running, but refer to them explicitly in prompts if needed to ensure they're used.

#### Setup (one-time)

Run once, per project or app, to establish a baseline; then use the funnel and pipeline skills for ongoing work.

###### `/facto:setup-facto`
Configures your project's repo to use Facto. Run this once in each project repo in which you want to use Facto. Configures worktree commands, issue tracking and worktree setup/teardown for isolation. Sets up the Facto mechanics themselves.

###### `/facto:setup-new-project`
Bootstrap the product direction and technical architecture of a brand-new project. Comprehensive interview about the problem, target users, features, UI design, and tech stack, then produces foundational `PRODUCT-REQUIREMENTS.md` and `TECHNICAL-DESIGN.md` documents that anchor the project.

###### `/facto:setup-design`
!!Very work-in-progress!!

One-time setup for an **existing** app: stands up `docs/design/` from the current state — walking the live UI and source code to produce a device-accurate, per-view design spec for every view, then writing the top-level `index.md`. Run once per surface to establish the evergreen baseline; `/facto:plan-design` maintains it from there. See `/facto:ref-design-system` for the doc contract it follows.

#### Front of the funnel

These produce the requirements/design documents that the pipeline consumes. You can also write your own requirements by hand and skip these.

###### `/facto:plan-product`
For a new feature or feature set in an existing project. Interviews about the problem, target users, and features, then produces a product requirements document. Does not cover visual design (use `/facto:plan-design`) or implementation and tech choices (use `/facto:plan-implementation`).

###### `/facto:plan-architecture`
For technical architecture decisions and high-level technical plans. Walks through functional and non-functional requirements, explores options with trade-offs, and produces an architecture document with a basic implementation plan.

###### `/facto:plan-design`
Designs a feature's UI before implementation planning — produces a view inventory, flow map, and per-view design specs. Sits between `/facto:plan-product` and `/facto:plan-implementation`, reads `/facto:ref-design-mock` for the mechanics of writing out the design-mock HTML file, and reads + updates the evergreen design docs (`/facto:ref-design-system`). Optional and explicit: the suite does not auto-run it, but use it whenever the feature has meaningful UI to nail down before planning.

###### `/facto:ref-design-mock`
The mechanics reference for producing the Figma-style interactive HTML design-mock file: template structure, design tokens, phone frames, layout bands, and the serve-and-inspect workflow. Used by `/facto:plan-design` to render screens, but also usable standalone when you just want a quick rendered mock of a feature without the full design step.

###### `/facto:ref-design-system`
The reference skill defining the contract for **project-wide, evergreen design documentation**: the `docs/design/` layout (a top-level `index.md`, and per surface a `design-system.md` plus per-view specs under `views/`), the "view" model (`screen`, `region`, and `overlay` as inclusive examples, not an exhaustive taxonomy), and the upsert routine that keeps it current. `/facto:plan-design` reads these docs and upserts them after each design task; the docs persist across tasks, unlike the per-task design mock. (Bootstrapped for existing apps by `/facto:setup-design`.)

#### Research

###### `/facto:research`
Turns a research question into a dated, cited HTML report. Scopes the question, runs parallel research subagents, synthesizes the report, then runs an adversarial fact-check loop to catch fabrications and stale claims before delivery. Use for deep-dives, comparisons, or competitive/market context.

#### Pipeline

Start here if you already have requirements (or use one of the front-of-funnel skills first).

##### `/facto:plan-implementation`
Takes product requirements, designs, or front-of-funnel outputs and produces a detailed implementation plan where each step = one commit, with validation commands and commit messages.

##### `/facto:implement`
Runs the plan autonomously: implements each step — inline or in a subagent, whichever it judges better for the build — validates after each (tests, lint, build), commits via `/facto:commit-or-amend`, runs `/facto:review-loop-code` at the end, and creates a PR via `/facto:pr`.

##### `/facto:review-loop-code`
Iterative review/fix/validate cycle on a stack of commits. Reviews the diff, fixes in-scope feedback, and folds fixes into the right commits via `/facto:commit-or-amend`. Keeps looping while findings are critical or important, treats an all-minor cycle as the last one, and keeps the cycle cap (default 5) as a backstop.

##### `/facto:pr`
Creates or updates a GitHub PR in a "clean, stacked commits" style -- in this style, large changes are broken up into several single-change commits, and iterations on a branch and PR are amended into existing commits on the branch if applicable, rather than tacking them on as new commits at the end. **This is a very personal PR style that may not be for everyone.** Also does some helpful things like detecting whether there's an existing PR already to update rather than creating a new one, and writing a thorough PR description with verification steps.

##### `/facto:iterate`
After a PR is open, applies follow-up feedback. Makes the code change, then hands off to `/facto:pr` for committing, pushing, and updating the PR. Triggers automatically when you request changes on a branch with an open PR.

#### Always available

##### `/facto:commit-or-amend`
Looks at uncommitted changes, decides which existing commit each change belongs to, and folds them in (amend or fixup) — or creates a net-new commit if the change is genuinely independent. Used throughout the pipeline; also useful directly.

#### Issue tracking

###### `/facto:observe`
Captures an observation about the product or app you're building as a GitHub Issue — a few words in, a well-formed Issue out. Routes it to a matching open or recently-closed Issue (commenting) or opens a new one, and can close an Issue on its own when positive evidence is strong.

#### Bug fixing

For going from a bug report to a verified, green PR. `/facto:fix-bug` is the entry point; the other two are reusable helpers it orchestrates (and both are usable standalone).

###### `/facto:fix-bug`
End-to-end, autonomous bug fix. Reproduces the bug (`/facto:repro-bug`), diagnoses the root cause, fixes it with adaptive escalation (a direct commit for small/localized fixes; `/facto:plan-implementation` + `/facto:implement` for large/structural ones), verifies against the logged repro steps, opens a PR (`/facto:pr`), and watches CI until green (`/facto:watch-and-fix-ci`). Guards against symptom-only fixes and against removing working functionality.

###### `/facto:repro-bug`
Reproduces a reported bug in the running app and returns precise, repeatable repro steps. Brings up the app, drives it (exploring when the report lacks exact steps), then distills the minimal sequence and evidence — or reports a clean "could not reproduce". First step of `/facto:fix-bug`, also usable standalone.

###### `/facto:watch-and-fix-ci`
Makes CI pass on the current branch's open PR. Watches the checks, and for each failure pulls its logs, reproduces it locally by re-running that check's own command, fixes the root cause, pushes via `/facto:iterate`, and loops until green. Guards against silencing CI by deleting legitimate tests. Final step of `/facto:fix-bug`, also usable standalone.
