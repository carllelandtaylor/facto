---
name: setup-facto
description: "Set up the Facto mechanics. Adds the task-* worktree commands to your shell PATH (once per machine), then, for a single repo, optionally wires it to a GitHub Issues or Linear tracker by writing .facto/settings.json, sets whether /facto:pr opens new PRs as drafts, and drops worktree setup/teardown hook stubs. For a multi-repo workspace (a directory of sibling repos where one task can span several of them), it writes .facto/workspace.json, adds the workspace instructions to the workspace CLAUDE.md, and drops workspace hook stubs. Run it once after installing the facto plugin, and again in each new project or workspace you want to set up. Invoke with /facto:setup-facto. Procedure skill (follow the phases in order)."
disable-model-invocation: true
color: yellow
---

# Setup Facto

> **Model:** when run as a subagent, prefer `model: sonnet`.

Wire up the Facto mechanics so a user goes from "plugin installed" to "ready to work" with no hand-editing of dotfiles or config. Two scopes:

- **Machine-global (once):** put the `task-start` / `task-list` / `task-cd` / `task-end` worktree commands on the user's shell PATH (Phases 1–2).
- **Per-project (per repo, optional):** wire the current repo to a GitHub Issues + Project tracker, set whether `/facto:pr` creates new PRs as drafts, and drop worktree hook stubs (Phases 3–4).
- **Per-workspace (multi-repo, optional):** configure the current directory as a workspace of sibling repos (Phase W, in place of Phases 3–4).

Phase 0 asks which of the two per-project setups applies.

The machine-global phases are idempotent — re-running this skill in a new project skips them and just does the per-project setup.

## Phase 0: Single-repo or multi-repo?

Detect two facts, to show as a hint:

```bash
if git rev-parse --show-toplevel >/dev/null 2>&1; then echo "Current directory is inside a git repo."; else echo "Current directory is not a git repo."; fi
n=0; for d in */; do [[ -e "${d}.git" ]] && n=$((n+1)); done; echo "Immediate subdirectories that are git repos: $n"
```

Then ask in plain text, and wait for the answer. Always ask; never decide from the detected facts alone:

> "Is this a single-repo project, or a multi-repo workspace (a directory of sibling repos where one task can span several of them)? (Detected: <the two facts above>.)"

- **Single-repo:** run Phases 1–5.
- **Multi-repo workspace:** run Phases 1–2, then Phase W, then Phase 5.

## Phase 1: Resolve this facto checkout

Use the `bin/` directory **through the install symlink** `~/.claude/skills/facto`, not the checkout it resolves to, and confirm it is present:

```bash
FACTO_BIN="$HOME/.claude/skills/facto/bin"
test -x "$FACTO_BIN/task-start.sh" || { echo "ERROR: '$FACTO_BIN' has no task-start.sh — is ~/.claude/skills/facto symlinked to your Facto checkout's plugins/facto?" >&2; exit 1; }
echo "Facto bin: $FACTO_BIN"
```

Never resolve the symlink (no `readlink -f`, no `pwd -P`) when building `FACTO_BIN`. The scripts must be found through the same symlink as the skills, so that re-pointing it (as `fi-task-test.sh` does while Facto itself is being developed) switches the `task-*` scripts together with the skills. A PATH entry that names the checkout directly keeps running that checkout's scripts whatever the symlink points at.

## Phase 2: Put the worktree commands on PATH (machine-global, idempotent)

The `task-*` commands run in the user's own terminal and must be **sourced** (they `cd` into the new worktree), so they go in the shell profile as a PATH entry plus `source` aliases.

Pick the profile file for the user's interactive shells:

```bash
case "$(basename "${SHELL:-bash}")" in
  zsh)  PROFILE="$HOME/.zshrc" ;;
  bash) PROFILE="$HOME/.bashrc" ;;
  *)    PROFILE="$HOME/.profile" ;;
esac
echo "Profile: $PROFILE"
```

Tell the user which file you picked. (If they keep their config elsewhere, let them name the file and use that instead.)

Then write the block idempotently — if the Facto sentinel is already present, report it, update the PATH line only if `$FACTO_BIN` differs, and add any of the four `task-*` aliases below that the block is missing (an older block has no `task-cd`); otherwise append:

```bash
if grep -qsF '# facto: worktree commands on PATH' "$PROFILE"; then
  echo "Facto PATH block already present in $PROFILE:"; grep -nF 'facto' "$PROFILE"
  # If the existing PATH points at a different bin, edit just that one line in place.
else
  printf '\n# facto: worktree commands on PATH\nexport PATH=%q:"$PATH"\nalias task-start='"'"'source task-start.sh'"'"'\nalias task-end='"'"'source task-end.sh'"'"'\nalias task-list='"'"'source task-list.sh'"'"'\nalias task-cd='"'"'source task-cd.sh'"'"'\n' "$FACTO_BIN" >> "$PROFILE"
  echo "Added Facto worktree commands to $PROFILE"
fi
```

When updating an existing block, edit only the affected line(s) — never rewrite the profile wholesale.

## Phase 3: Wire this repo to a tracker (single-repo only, optional)

Ask the user which tracker the **current repo** should use. The pipeline skills (`facto:plan-implementation`, `facto:implement`, `facto:pr`) and the `task-start --issue` / `--branch` flags read tracker config from `.facto/settings.json` in the repo root; without it those behaviors silently degrade to no-op.

> "Which task tracker should this repo use — GitHub Issues + a Project board, Linear, or none? If you pick one, I'll write a `.facto/settings.json` that wires it up."

Pull requests are GitHub PRs either way; only issue tracking varies.

**If none:** skip to Phase 3c.

**If Linear:** go to "Phase 3b: Linear" below.

**If GitHub Issues:** run a short sub-interview, one question at a time:

1. **GitHub repo slug** — default: `gh repo view --json nameWithOwner -q .nameWithOwner` from the current repo. Ask if the remote isn't set yet (e.g. `owner/repo`).
2. **GitHub Project** — ask:
   - Owner (default: the same GitHub user/org as the repo)
   - Display name (the project's title, e.g. `Notepad Pro Roadmap`)
   - Whether the project already exists. If it does, ask for its number. If it doesn't, offer to create it now — `gh project create --title "<name>" --owner "<owner>" --format json` — and read the `number` from the output.
3. **Status field name** — default: `Status`. Ask if they want a different name.
4. **Status option names** — default the five used in Facto (`Backlog`, `In progress`, `In review`, `In test`, `Done`). Ask whether to rename any.
5. **`pr_link_format`** — ask whether `facto:pr` should use `Resolves #{issue}` (auto-close on merge, GitHub default) or `Refs #{issue}` (no auto-close). Default: `Resolves #{issue}`.

Write `.facto/settings.json` in the repo root (`git rev-parse --show-toplevel`) with the answered values. Use this skeleton (substitute the user's answers):

```json
{
  "tracker": {
    "type": "github-issues",
    "repo": "<owner/repo or null to auto-resolve from origin>",
    "project": {
      "owner": "<owner>",
      "number": <number>,
      "name": "<display name>"
    },
    "status_field": "<status field name>",
    "status_values": {
      "backlog":     "<backlog name>",
      "in_progress": "<in-progress name>",
      "in_review":   "<in-review name>",
      "in_test":     "<in-test name>",
      "done":        "<done name>"
    },
    "branch_issue_pattern": "^[a-z]+/(?<issue>[0-9]+)-",
    "pr_link_format": "<Resolves #{issue} or Refs #{issue}>",
    "skill_signature_prefix": "{skill} says:",
    "labels": {
      "ignore": ["test-fi"]
    }
  }
}
```

To keep task planning docs somewhere other than the default `facto-tasks/`, add a top-level `"tasks_dir": "<relative-or-absolute-path>"` to this file. Omit it to use the default.

Then go to Phase 3c.

### Phase 3b: Linear

Linear is reached through its MCP server, which only agents can call — shell scripts cannot. Two consequences to state to the user before configuring anything:

- **`/facto:observe` is unavailable on Linear** in this release. It stops with an error on a Linear repo.
- **`task-start` cannot fetch from Linear.** Starting a task means pasting the branch name Linear generates (`task-start --branch <name>`) or giving an identifier plus words (`task-start --issue ENG-42 add csv export`). It also cannot set the issue's state; the first skill to pick the task up does that.

Then run the sub-interview:

1. **Workspace slug** — the segment in Linear URLs, e.g. `acme-labs` in `https://linear.app/acme-labs/issue/ENG-42/…`.
2. **Team** — the team's *name*, which is what the MCP tools accept. `list_teams` enumerates them.
3. **Team key** — the uppercase prefix in issue identifiers, e.g. `ENG` in `ENG-42`.
4. **Branch prefix** — the leading segment of Linear's generated branch names, usually the user's Linear username. Read it off any issue's `gitBranchName` via `get_issue` rather than guessing.
5. **Status mapping** — enumerate the team's real workflow states with `list_issue_statuses` and map Facto's five keys onto them. **Do not assume Linear's defaults exist.** Teams vary: a team may have no `In Review` state, and no Linear team has an equivalent of Facto's `In test`. For each Facto key with no natural counterpart, ask which existing state it should map onto and tell the user what that costs — e.g. mapping `in_review` onto `Done` means an issue reads Done from the moment a PR opens, not when it merges.
6. **`promote_from_status_types`** — the `statusType` values that count as "not started", so a skill beginning work knows what it may promote. Usually `["backlog", "unstarted"]`; confirm against the states enumerated above.
7. **`pr_link_format`** — ask whether to use a magic word (`Fixes {issue}`) so Linear can move the issue when the PR merges, or a plain reference (`{issue}`) for human readers only. Linear links the PR from the branch name regardless.

Write `.facto/settings.json` with the answered values:

```json
{
  "tracker": {
    "type": "linear",
    "workspace": "<workspace slug>",
    "team": "<team name>",
    "team_key": "<TEAM>",
    "branch_prefix": "<branch prefix>",
    "status_values": {
      "backlog":     "<backlog state>",
      "in_progress": "<in-progress state>",
      "in_review":   "<in-review state>",
      "in_test":     "<in-test state>",
      "done":        "<done state>"
    },
    "promote_from_status_types": ["backlog", "unstarted"],
    "branch_issue_pattern": "^[^/]+/(?<issue>[a-z][a-z0-9]*-[0-9]+)-",
    "pr_link_format": "<Fixes {issue} or {issue}>",
    "skill_signature_prefix": "{skill} says:",
    "labels": {
      "ignore": []
    }
  }
}
```

`repo`, `project`, and `status_field` are absent by design — Linear holds lifecycle state in per-team workflow states, not a project board with a single-select field.

Finally, tell the user how to connect the MCP server if it isn't already, and that they must authenticate before any skill can reach Linear:

```bash
claude mcp add --transport http --scope project linear https://mcp.linear.app/mcp
```

Then `/mcp` → `linear` → complete the OAuth login. Note that project scope writes `.mcp.json` at the repo root, which git worktrees only see once it is committed.

## Phase 3c: Initial state for new PRs (per-project, optional)

Ask this whatever tracker was chosen in Phase 3, including none:

> "Should PRs that `/facto:pr` creates in this repo start as drafts or as open PRs? Default: open."

**If open:** an absent setting already means open. If `.facto/settings.json` does not exist, write nothing. If it exists (a re-run may find an earlier `draft`), remove the key with `jq`, dropping `pr` if it is left empty:

```bash
SETTINGS="$(git rev-parse --show-toplevel)/.facto/settings.json"
[[ -f "$SETTINGS" ]] && jq 'if (.pr|type) == "object" then del(.pr.initial_state) | if .pr == {} then del(.pr) else . end else . end' "$SETTINGS" > "$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
```

**If draft:** merge a top-level `"pr": { "initial_state": "draft" }` into `.facto/settings.json` at the repo root (`git rev-parse --show-toplevel`), creating the file as `{}` first if it does not exist. Merge with `jq` so every other key is kept — never overwrite the file:

```bash
SETTINGS="$(git rev-parse --show-toplevel)/.facto/settings.json"
mkdir -p "$(dirname "$SETTINGS")"
[[ -f "$SETTINGS" ]] || echo '{}' > "$SETTINGS"
jq 'if (.pr|type) != "object" then .pr = {} else . end | .pr.initial_state = "draft"' "$SETTINGS" > "$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
```

A `settings.json` with no `tracker` key is valid; `facto-helper.sh tracker.exists` still reports no tracker.

## Phase 4: Worktree hook stubs (single-repo only, optional)

Ask whether this repo needs per-task setup/teardown (install deps, copy `.env`, run migrations, start/stop services, free ports). If yes, create stub hooks in the repo's `.facto/` dir (don't overwrite existing ones):

- `.facto/worktree-setup.sh` — runs after `task-start` creates a worktree.
- `.facto/worktree-teardown.sh` — runs before `task-end` removes it.

Each receives the worktree path as `$1`. Seed them as executable no-op templates with commented examples, and tell the user to fill them in.

## Phase W: Set up a multi-repo workspace (workspace only; in place of Phases 3–4)

Run this in the workspace directory, the directory that holds the sibling repos. Call it `<ws>`. Workspace tasks have no tracker yet, so do not ask the tracker question.

### W1. Clone URL template

`task-add-repo.sh` clones a missing repo from a `clone_url` template in `<ws>/.facto/workspace.json`, where `{repo}` stands for the repo name. Suggest a template from an existing member repo: take its `upstream` remote URL (or `origin` if there is no `upstream`) and convert it to the form `https://github.com/<org>/{repo}.git`:

```bash
for d in */; do
  [[ -e "${d}.git" ]] || continue
  url="$(git -C "$d" remote get-url upstream 2>/dev/null || git -C "$d" remote get-url origin 2>/dev/null)" || continue
  echo "$url" | sed -E 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)([^/]+)/.*$#https://github.com/\2/{repo}.git#'
  break
done
```

Show the suggestion (if any) and ask the user to confirm or edit it; a non-GitHub host works with any template that contains `{repo}`. Then merge it into `workspace.json`, keeping every other key:

```bash
CLONE_URL='https://github.com/<org>/{repo}.git'   # the confirmed template
WS_JSON=".facto/workspace.json"
mkdir -p .facto
[[ -f "$WS_JSON" ]] || echo '{}' > "$WS_JSON"
jq --arg u "$CLONE_URL" '.clone_url = $u' "$WS_JSON" > "$WS_JSON.tmp" && mv "$WS_JSON.tmp" "$WS_JSON"
```

### W2. Initial state for new PRs

Ask the Phase 3c question ("Should PRs that `/facto:pr` creates start as drafts or as open PRs? Default: open."). Follow Phase 3c's open and draft instructions, writing to `<ws>/.facto/settings.json`. Compute `SETTINGS` as `"$PWD/.facto/settings.json"` instead of using `git rev-parse`, since the workspace directory is not itself a git repo.

### W3. Workspace CLAUDE.md

Claude Code loads `CLAUDE.md` from every parent directory, so a section in `<ws>/CLAUDE.md` reaches every task session below it. Append the section below unless the sentinel `<!-- facto:workspace -->` is already in the file, so re-runs do not duplicate it:

```bash
if grep -qsF '<!-- facto:workspace -->' CLAUDE.md; then
  echo "Facto workspace section already present in CLAUDE.md"
else
  cat >> CLAUDE.md <<'EOF'

<!-- facto:workspace -->
## Facto workspace

- Each directory under `.facto/worktrees/` is an isolated workspace task. Work only inside the task directory you were started in.
- To add a repo to the current task, run `task-add-repo.sh <repo>` from the task directory. It clones the repo into the workspace if needed and creates the task's worktree of it, on a new branch named after the task.
- Decide each repo's base branch before adding it. `task-add-repo.sh <repo> --base <remote>/<branch>` starts the task branch from that branch and makes `/facto:pr` target it; `task-add-repo.sh <repo> --branch <name>` checks out an existing branch instead. If you later move a repo's branch onto a different base, run `task-add-repo.sh <repo> --base <ref>` again to record it.
- All tasks share each repo's branches. Never create, rename or reuse a branch that another task may be using.
- Never run `git clone` or `git worktree add` directly to bring a repo into a task.
- Never push to a repo, or fork one, outside `/facto:pr`.
- Planning docs live in the task directory's `planning/` and are deleted when the task ends.
EOF
  echo "Added Facto workspace section to CLAUDE.md"
fi
```

### W4. Hook stubs

Ask whether the workspace needs per-task setup/teardown (install deps, start or stop services, allocate ports). If yes, create these stubs in `<ws>/.facto/`, skipping any that already exist:

- `worktree-setup.sh` runs once when a task starts (`start`), then once for each repo added (`add-repo`).
- `worktree-teardown.sh` runs once when the task ends (`end`), before any worktree is removed.

Only the workspace hooks run in a workspace task; a repo's own hooks do not. A hook may call a repo's hook if wanted.

```bash
mkdir -p .facto
for hook in worktree-setup worktree-teardown; do
  f=".facto/$hook.sh"
  if [[ -e "$f" ]]; then echo "$f already exists; left unchanged"; continue; fi
  cat > "$f" <<'EOF'
#!/usr/bin/env bash
# Workspace task hook. Facto runs this with the task directory as $1 and these
# environment variables:
#   FACTO_TASK_DIR    absolute path of the task directory (same as $1)
#   FACTO_TASK_SLUG   the task's slug
#   FACTO_TASK_INDEX  the lowest non-negative integer not used by another task
#                     in this workspace; use it to avoid port clashes
#   FACTO_TASK_EVENT  start | add-repo | end
#                     (setup runs on start and add-repo; teardown runs on end)
#   FACTO_TASK_REPO   the repo just added (add-repo only)
#   FACTO_TASK_REPOS  newline-separated names of the repos in the task
#                     (empty on start)
# A non-zero exit is reported to the user.
set -euo pipefail

task_dir="$1"

# Example: derive per-task ports from the task index.
# PORT=$((8080 + FACTO_TASK_INDEX * 10))

case "$FACTO_TASK_EVENT" in
  start)
    : # runs once when the task is created
    ;;
  add-repo)
    : # runs after each repo is added; the repo is "$FACTO_TASK_REPO"
    ;;
  end)
    : # runs once when the task ends, before worktrees are removed
    ;;
esac
EOF
  chmod +x "$f"
  echo "Created $f"
done
```

Tell the user to fill in the `case` branches.

## Phase 5: Activate and verify

PATH/alias changes only take effect in new shells. Report to the user:

- The profile file the PATH block went in, and that they should open a new terminal (or `source` it) for `task-start`/`task-list`/`task-cd`/`task-end` to work.
- Which tracker was configured, if any, and what was written to `.facto/settings.json`. Verify it parses with `facto-helper.sh tracker.field type`, which should print the configured type. Then check a tracker-specific field: `tracker.field repo` prints the repo slug on GitHub Issues; `tracker.field team` prints the team name on Linear. For Linear, also restate that the MCP server must be authenticated and that `/facto:observe` is unavailable.
- If Phase 3c wrote the PR initial state, verify it with `facto-helper.sh pr-initial-state`, which should print `draft`.
- Which worktree hook stubs were created, if any.

For a workspace, replace the tracker, `settings.json` and hook-stub checks above with these:

- Run `facto-helper.sh workspace-root` in the workspace directory. It should print that directory's absolute path.
- Report the files written: `.facto/workspace.json` (and its `clone_url`), `.facto/settings.json` if the draft answer wrote it, the `CLAUDE.md` section (or that it was already present), and any hook stubs created.
- State that workspace tasks have no tracker yet.
