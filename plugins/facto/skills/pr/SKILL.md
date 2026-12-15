---
name: pr
description: "TRIGGER when: a PR needs to be created or updated — whether you have uncommitted changes, unpushed commits, or the PR description is stale. Uses facto:commit-or-amend for commits, then pushes and creates or updates the GitHub PR. Procedure skill (follow the phases in order)."
color: blue
---

# PR Creation / Update Skill

> **Model:** when run as a subagent, prefer `model: sonnet`.

Create or update a GitHub pull request with a thorough summary, requirements context, and verification steps. If a PR already exists for the current branch, it will be updated in place rather than creating a duplicate. A task can span several repos; the skill runs once per repo that has changes, so each such repo gets its own PR.

## Supporting Files

- **PR body template** — the structure and format to follow for the PR description: [pr-body-template.md](pr-body-template.md)

## Core Rule

**Run all phases to completion without stopping.** This skill must proceed through every phase (1 through 7) in a single invocation. Do not return control to the user between phases unless a phase explicitly requires user input (e.g., asking for a reason). After any subagent completes, immediately continue to the next phase.

## User Authorization for Force-Push-with-Lease

> **User authorization for force-push-with-lease.** Running `/facto:pr` constitutes user pre-authorization for `git push --force-with-lease` on the current branch when `facto:commit-or-amend` has rewritten history. The user has reviewed this authorization and accepts it by invoking this skill. `--force-with-lease` (never bare `--force`) preserves the safety net: it refuses to push if the remote moved unexpectedly.
>
> The lease is the plain `--force-with-lease`, with no explicit value: it leases against the remote-tracking ref, which records what this clone last saw. That is the comparison that catches someone else having pushed to the branch in the meantime. Never substitute an explicit `--force-with-lease=<branch>:<sha>` read live from the remote — that value always matches, so the push can never be refused and the lease quietly becomes a bare `--force`. You do not construct this yourself; Phase 5 runs the command `facto-helper.sh push-plan` prints.

---

## Input

You should have or be given:
- A stack of commits to include in the PR
- Requirements or goals for the changes
- Optionally: product requirements docs, design docs, or ticket links
- Optionally: context on technical choices made (new libraries, APIs, services, patterns — what was chosen, what alternatives were considered, and why)

If a caller already supplied the base ref, the reason for the change, a one-line summary, or the PR number, use those and skip re-deriving them. When run standalone, derive everything yourself from the Phase 1 inspection below — never depend on caller-passed context.

---

## Phase 1: Gather Context

Gather all branch state for every repo in the task in **one** command — each separate call re-bills the full cached context, so batch them. `facto-helper.sh task-repos` prints the absolute path of each repo in the task, one per line; in a single-repo project it prints one entry, the current repo, so the loop runs once:
```bash
facto-helper.sh task-repos | while read -r repo; do
  echo "---REPO $repo---"
  (cd "$repo" || exit; BASE="$(facto-helper.sh base-ref)" || { echo "base=ERROR"; exit; }; echo "base=$BASE"; \
    git branch --show-current; echo '---LOG---'; git log "$BASE"..HEAD --oneline; echo '---STAT---'; \
    git diff "$BASE"...HEAD --stat; echo '---STATUS---'; git status --porcelain; echo '---PUSH---'; \
    facto-helper.sh push-plan)
done
```
If a repo prints `base=ERROR`, it has no `origin` or `upstream` remote ref to compare against: ask the developer for that repo's base ref, and use it wherever this skill runs `facto-helper.sh base-ref` for that repo. For each repo this returns the base ref, the branch name, the commits going into the PR, the changed files, the working-tree state, and the push plan. The `action=` line of the push plan is the signal for whether anything needs pushing: `nothing-to-push` means the remote already has this branch's work, and any other value (`first-push`, `push`, `force-with-lease`) means there is something to push. Phases 2 to 7 use each repo's own base ref and run once per repo that remains after the checks below.

If any repo's working tree is not clean (staged or unstaged changes exist), run `/facto:commit-or-amend` via the Skill tool once with any relevant context, then continue — do not stop. It commits in every repo that has changes and works out each repo's base ref itself. This preserves its full fixup/attribution behavior.

Drop a repo from the rest of the run when it has no commits ahead of its base and a clean working tree. If `action=nothing-to-push` **and** the working tree was clean for every remaining repo, there are no new changes to reflect — report "Nothing new to put in a PR" and stop. Both conditions are required: a dirty tree means `/facto:commit-or-amend` runs first and creates commits, which changes the answer, so the push plan read before that commit no longer applies.

---

## Phase 2: Determine the Branch

Run this phase for each repo.

- If you are already on a non-main branch (e.g. `feat/foo`, `fix/bar`), use it as the PR branch — no need to ask. In a workspace task every repo is already on its task branch, because `task-add-repo.sh` created it.
- If you are on `main` (or `master`), **never ask the developer for a branch name**. Either exit early or derive a name and create the branch yourself.

  1. Check whether there is anything to PR (one command):
     ```bash
     echo "ahead=$(git rev-list "$(facto-helper.sh base-ref)"..HEAD --count)"; git status --porcelain
     ```
     If `ahead` is `0` AND `git status --porcelain` is empty, there is nothing to PR — exit with: `Nothing to PR — working tree clean and no commits ahead of its base. Make changes first.`

  2. Otherwise, **derive a branch name** from the commits / working tree:
     - **Prefix** — use the conventional-commit type of the first commit ahead of the base (`feat/`, `fix/`, `chore/`, `docs/`, `refactor/`, `test/`, etc.). If the first commit subject is not in conventional-commit form, default to `chore/`.
     - **Slug** — derive a short kebab-case description (3–5 words) from common keywords across the commit subjects ahead of the base. If no commits exist yet, slugify from the staged/unstaged file paths or a short summary of the working-tree diff.
     - Example: commits `feat(auth): add X` + `feat(auth): tweak Y` → `feat/auth-add-x-and-tweak-y`.

  3. Create and switch to the branch, then continue:
     ```bash
     git checkout -b <derived-name>
     ```

---

## Phase 3: Clarify the Reason for the Change (if not already known)

The PR body must include why this change is being made. If you don't already know it from the conversation context or provided requirements, ask the user before proceeding:

> "What's the reason for this change? I want to include it in the PR description."

---

## Phase 4: Capture Screenshots of Visual Changes

This phase runs after the reason is known and before the push, so any captured screenshots are committed on the branch and can be referenced in the PR body (Phase 6). The whole phase is **autonomous** — never ask the developer.

Make the cheap visual/not-visual judgment (4a) yourself. If the change is visual, delegate the capture-and-commit work (4b–4f) to a **subagent** (Agent tool) so the heavy image tokens stay out of this skill's context. The subagent returns **only** the list of committed screenshot paths and their labels (or, on failure, the 4g reason) — never the images themselves.

### 4a. Judge whether the change is visual

Decide, **on your own judgment**, whether the changes in this PR could plausibly affect the UI/UX that a person sees or interacts with. Do not rely on any checklist, file-extension list, or heuristic — reason about what the change actually does. If the change could not affect the UI/UX, **skip the rest of this phase** (no Screenshots section will be added to the PR body).

### 4b. Resolve the screenshots directory

Screenshots belong to the task, not to one repo, so this phase runs once. Run `facto-helper.sh task-docs-committed`: it prints `yes` when the task's docs are committed to the repo, and `no` when they are not (a workspace task, whose planning docs and screenshots must stay out of the upstream repos).

```bash
SHOTS_DIR="$(facto-helper.sh task-dir)/screenshots"
```
If `facto-helper.sh task-dir` fails (not in a task worktree / on a feature branch), resolve it with a short kebab-case slug: `SHOTS_DIR="$(facto-helper.sh task-dir "<slug>")/screenshots"`. Then `mkdir -p "$SHOTS_DIR"`.

### 4c. Clean up stale screenshots (re-runs / iterations)

If `$SHOTS_DIR` already contains screenshots from a previous run, the current change may no longer match them. Remove the stale ones before capturing fresh ones so the directory always reflects the current app. When `task-docs-committed` printed `yes`:
```bash
git rm -q "$SHOTS_DIR"/* 2>/dev/null || true
```
When it printed `no`, the files are not tracked, so delete them with `rm -f "$SHOTS_DIR"/*` instead.

### 4d. Bring up the app and capture the after-state

Capture every distinct surface the change affects (no cap). Determine how to run THIS project and capture it, in this order of preference:
- A **project-specific run skill** or documented run instructions, if the project has one.
- The built-in **`run`** / **`verify`** skills.
- For web UIs: **Playwright MCP** — `browser_navigate` to the running app, then `browser_take_screenshot`.
- For native mobile: boot or attach an **emulator/simulator**, launch the app, navigate to the affected screen(s), and capture.

Save each capture into `$SHOTS_DIR` with a descriptive, labeled filename, e.g. `dashboard-after.png`.

### 4e. Capture the before-state (best-effort)

When the change **modifies an existing screen** (not a brand-new one) and the base version is cheaply runnable, capture the matching "before":
- In the repo the change is in, create a throwaway worktree at the merge-base: `git worktree add <tmp> "$(git merge-base "$(facto-helper.sh base-ref)" HEAD)"`, with `<tmp>` from `mktemp -d` — never inside a workspace task directory, where any worktree counts as a task repo.
- Run that version, capture the same surface(s) into `$SHOTS_DIR` as `*-before.png`.
- Remove the worktree afterward: `git worktree remove <tmp> --force`.

For brand-new screens, capture after-only. If running the base version is impractical (expensive rebuild, missing services), skip the before-state and note it — do not block on it.

### 4f. Commit the screenshots

When `task-docs-committed` printed `no`, do not commit the screenshots — they would go into the upstream repo. Leave them in `$SHOTS_DIR` and return their local file paths and labels. Phase 6 lists the labels in the placeholder form of the Screenshots section, and Phase 7 gives the developer the local paths.

Otherwise, still inside the capture subagent, commit the screenshots, invoking `/facto:commit-or-amend` via the Skill tool. Stage **only** `$SHOTS_DIR` — never `git add -A`. Use a commit message like `chore: add screenshots for <task-slug>`. This commit lands before the next phase pushes the branch.

### 4g. If capture is not possible

If the change is visual but no viable way to run the app and capture a screenshot exists, capture nothing and record the specific reason (e.g. "no emulator available", "app build failed"). The Create/Update PR phase will emit the **placeholder** form of the Screenshots section with that reason instead of a directory pointer. Capture failures **warn and continue** — they must not abort the PR.

> **Never wrap `git` in `bash -c '...'` or any shell wrapper** in this phase either — always invoke the literal command.

---

## Phase 5: Push the Branch

Do this for each repo. In a workspace task (`facto-helper.sh workspace-root` succeeds), first check that the repo has somewhere to push; in a single-repo project skip straight to the push plan below:
```bash
git -C <repo> remote get-url origin
```

If this fails, the repo has no `origin` remote, which in a workspace task means the developer has no fork of it yet. Take the upstream slug from the `repo=` line of `(cd <repo> && facto-helper.sh pr-target)`. Ask the developer, every time: "`<repo>` has no fork yet. Fork `<upstream slug>` to your account and push there?" Do not create a fork without an explicit yes.

- **Yes:** run `gh repo fork <upstream slug> --clone=false --remote=false`, then `git -C <repo> remote add origin <fork url>` and `git -C <repo> fetch origin`.
- **No:** skip this repo's push and PR, and report it as skipped in Phase 7.

Then, in the repo, ask for the push plan and run the command it gives you:
```bash
facto-helper.sh push-plan
```

It prints `action=` and `command=` (among other fields). Run the `command=` line **verbatim** — it is already the correct push for this branch's state. If `action=nothing-to-push`, the `command=` line is empty; skip the push entirely and go to Phase 6.

The three possible commands, for recognition only — do not choose between them yourself:

| `action` | `command` |
|---|---|
| `first-push` | `git push -u origin <branch>` |
| `push` | `git push origin <branch>` |
| `force-with-lease` | `git push --force-with-lease origin <branch>` |

> **Why this is delegated, and not decided here.** The obvious check — "does this branch have an upstream?" — is wrong, and got this exact skill wrong (Issue #116). Having an upstream does **not** imply a same-named remote branch exists: `task-start.sh` creates task branches with `git worktree add … origin/<main>`, so every Facto task branch has an upstream of `origin/main` before it has ever been pushed. Reading `@{u}` therefore made a never-pushed branch look already-pushed, and produced a plain `git push` where a `git push -u origin <branch>` was needed. `push-plan` keys on `git ls-remote --heads origin <branch>` instead, which is the question that actually matters. Do not reintroduce an `@{u}` check here.

> **Never wrap `git push` in `bash -c '...'` or any shell wrapper** — this triggers the auto-mode classifier's bypass-detection and hardens its stance for the session. Always invoke the literal command.

---

## Phase 6: Create or Update the PR

Do this for each repo that was not skipped in Phase 5.

**Which repo the `gh` commands target.** Run `facto-helper.sh pr-target` in the repo. It prints `repo=`, `head=` and `base=` lines. When `repo=` is non-empty (a workspace repo with an `upstream` remote), the PR belongs on that upstream repo, not the fork: every `gh pr` command in this phase passes `--repo <repo>`, and `gh pr create` also passes `--head <head>`, plus `--base <base>` when `base=` is non-empty (the branch's recorded base, such as a release branch; empty means the repo's default branch). When `repo=` is empty, the `gh pr` commands take no `--repo` or `--head`. Where this phase shows a bare `gh pr …` command, add those flags when `repo=` is non-empty.

First, check if a PR already exists for the current branch (when `repo=` is non-empty, look it up as `gh pr view <head> --repo <repo>`):
```bash
gh pr view --json number,url,state 2>/dev/null
```

- **If a PR exists and its state is `OPEN`:** update it using the targeted-edit process below.
- **If a PR exists and its state is `MERGED`:** ignore it and create a new one with `gh pr create` — the previous PR is no longer active. Apply "Initial state (first creation only)" below.
- **If a PR exists and its state is `CLOSED`:** ask the user what they want to do — reopen the existing PR (`gh pr reopen <number>`), create a new one, or stop. If they choose to create a new one, apply "Initial state (first creation only)" below.
- **If no PR exists:** create one with `gh pr create` using the body structure below, plus the "Initial state (first creation only)" and "Active Issue link + Status write" sections that follow.

### Updating an existing open PR

Never regenerate the body from scratch — the user may have made manual edits (new sections, screenshots, Loom links, reviewer notes, rewordings) that a wholesale replacement would destroy.

Do this in a single pass — fetch the body once, edit once, and do not re-read it afterward to verify:

1. Fetch the current body **once**: `gh pr view <number> --json title,body`
2. Treat it as the source of truth. Apply the minimum set of edits so it reflects the current branch state:
   - Stale info → correct in place
   - New info → add to the most appropriate existing section
   - Info no longer true → remove or revise that specific sentence/bullet
3. Leave everything else verbatim — including user-added sections and inline additions. If unsure whether something is stale, keep it.
   - **Screenshots section (targeted edit):** Treat `## Screenshots` like any other section under the never-regenerate rule. If Phase 4 produced screenshots and the body has no Screenshots section, add one (captured form). If a Screenshots section already exists, refresh only its directory pointer and file list to match the currently committed screenshots. If the change is non-visual, leave the body's Screenshots handling untouched. Preserve all other manual edits verbatim.
4. Apply with a single `gh pr edit <number> --body "..."`. Do not fetch the body again to confirm.

**Update path — explicit no-write rule:** Do **not** insert or modify any `Resolves #N` line on the update path, do **not** set Project Status, and do **not** change the PR's draft/open state. Update-path Status changes are handled by other automation (or by the developer), not here. This preserves the "never regenerate the body" invariant against manual edits.

### Initial state (first creation only)

Whether a new PR starts as a draft is a per-repo setting (`.pr.initial_state` in `.facto/settings.json`). Before invoking `gh pr create`, read it:

```bash
facto-helper.sh pr-initial-state
```

It prints `draft` or `open`. If it prints `draft`, add `--draft` to `gh pr create`; if it prints `open`, add nothing. This applies to every path that runs `gh pr create` — no PR exists, the previous PR is `MERGED`, or the user chose to create a new one after a `CLOSED` PR.

Only creation sets the state. The update path and the reopen path (`gh pr reopen`) never change whether a PR is a draft, and this skill never marks a PR ready or converts it back to a draft. A draft PR still gets the `in_review` Status write below — a draft is still a solution up in a PR.

### Active Issue link + Status write (first creation only)

Before invoking `gh pr create`, resolve the active issue with `facto:ref-tracker`'s `resolve_active_issue`.

If there is one, build the PR-link line following `facto:ref-tracker`'s "How to link a PR to the active issue", and insert it as the **second line of the `## Summary` section** (immediately after the one-line summary). The line's form comes from the tracker's `pr_link_format`, so it reads `Resolves #123` on GitHub Issues and `Fixes SIO-9` on Linear. Example body fragment:

```
## Summary
<One-line summary>

Resolves #123

## Reason for change
…
```

After `gh pr create` succeeds and the PR URL is captured, apply `facto:ref-tracker`'s `set_issue_status` with the `in_review` key. Status-write failures **warn and continue** — PR creation is the deliverable.

If no active issue resolves, skip both the link insertion and the status write — proceed with the current behavior.

Note that the PR itself is always a GitHub PR: only issue tracking varies by `tracker.type`. Every `gh pr` command in this skill is unaffected.

### Body structure for new PRs

Build the body from the structure in [pr-body-template.md](pr-body-template.md) — it defines every section (Summary, Reason for change, What changed, Screenshots, Notable technical choices, Verification) and the footer. The facto:pr-specific rules the template does not cover:

- **Summary → Active Issue link:** insert the `Resolves #N` line per "Active Issue link + Status write" above.
- **Screenshots:** fill per "Filling the Screenshots section" below.
- **Verification → Manual:** each step must describe something that could fail even if every file in the diff is exactly as shown — running a command, starting a dev server and exercising a path, checking a CI run's outcome, parsing a config with a real tool. Do NOT include steps that merely verify file existence, content presence, or line deletion — the diff already proves those.

  **Doc-only escape hatch.** For documentation-only, comment-only, gitignore, or pure-config PRs with no executable behavior, replace the numbered list with: `N/A — documentation-only change; diff review is sufficient.` Do not fabricate steps.

  | Bad (rejected) | Good (accepted) |
  |---|---|
  | `confirm file X exists` | `npx playwright test foo.spec.ts` |
  | `verify section Y is present` | `start dev server, click X, expect Y` |
  | `confirm line Z deleted` | `gh run view <id>` and confirm new job passed |
  | `ls path/*.md to confirm files added` | `act --list` to confirm YAML parses |

### Filling the Screenshots section

Fill the `## Screenshots` section using the outcome of **Phase 4 (Capture Screenshots)**:

- **Capture succeeded and committed** (`facto-helper.sh task-docs-committed` printed `yes`) → use the captured (pointer) form. Build the directory link from the repo and branch:
  ```bash
  REPO_SLUG="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
  BRANCH="$(git branch --show-current)"
  REL="$(realpath --relative-to="$(git rev-parse --show-toplevel)" "$SHOTS_DIR")"
  # Directory link: https://github.com/$REPO_SLUG/tree/$BRANCH/$REL
  ```
  List one bullet per committed screenshot file, labeled by screen/state and before/after where applicable.
- **Capture succeeded but not committed** (`task-docs-committed` printed `no`) → use the placeholder form: list each screenshot's label (screen/state, before/after), one bullet per file, and keep the unchecked `- [ ] Attach screenshots before merging` item. Never put the local file paths in the PR body: they mean nothing to reviewers and expose the developer's local directory layout.
- **Capture failed (Phase 4g)** → use the placeholder form: keep the unchecked `- [ ] Attach screenshots before merging` item and fill in the specific reason recorded in Phase 4g.
- **Non-visual change** (Phase 4 was skipped) → omit the `## Screenshots` section entirely.

### Linking the PRs to each other

After every repo's PR exists, if more than one PR was created or updated in this run, add or refresh a `## Related PRs` section in each of those PRs' bodies, listing the URLs of the other PRs. This is a targeted edit under the never-regenerate rule: fetch the body once, add the section (or replace only the contents of an existing `## Related PRs` section), place it before the closing `🤖 Generated` line, leave every other part of the body verbatim, and apply it with a single `gh pr edit <number> --body "..."`. When only one PR results, which includes every single-repo run, never add a `## Related PRs` section.

---

## Phase 7: Summary

Report one block per repo, headed by the repo path. A repo skipped in Phase 5 (the developer declined to fork it) or dropped in Phase 1 (nothing to PR) gets one line saying why; it has no PR URL. For each other repo, report:
- Whether the PR was **created** or **updated**
- The PR URL
- If **created**, whether it was created as a draft or as open
- The PR title
- A one-line summary of what the PR covers
- If `/facto:commit-or-amend` was run in Phase 1, list what happened — one line per commit that was added or amended, e.g.:
  - `amended into "Add webhook retry"` — folded in error handling fix
  - `new commit "Fix lint errors"` — addressed eslint warnings

After the per-repo blocks, if screenshots were captured but not committed (`task-docs-committed` printed `no`), list their local file paths so the developer can attach them to the PRs.

---

## Guidelines

- Keep the PR title short and in conventional commit format (e.g. `feat:`, `fix:`, `refactor:`)
- Verification steps must be specific enough that someone unfamiliar with the change can follow them
- End the PR body with: `🤖 Generated with [Claude Code](https://claude.com/claude-code)`
- On PR updates, never regenerate the body from scratch. Treat the existing body as the source of truth and apply targeted edits — correct stale info, add genuinely new info, leave everything else alone.
