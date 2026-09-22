# ship-it (isekai)

Ship the current branch as a PR. Invoked by `/prep-pr` Step 8, or directly.

This repo is monorepo-lite: `oracle/` (FastAPI, uv), `game/` (Godot 4.7),
`contract/` (JSON Schema + fixtures), `viewer/` (not started). The merge
gate's authority (Step 4) is `scripts/ci-local.sh`, which runs four jobs —
`oracle`, `viewer`, `scripts`, `game` — kept in step-label parity with
`.github/workflows/ci.yml` by `scripts/lib/ci_step_parity.py`. A PR that
touches only `docs/` still gets a clean run, since none of those jobs
exercise doc content, so a green run is not evidence that doc changes
themselves were reviewed for accuracy.

## Arguments

- `--draft` — open the PR as a draft
- `--title <title>` — override the generated title
- `--headless` — never prompt; on any ambiguity emit the block format `/prep-pr` expects

## Step 1: Preconditions

```bash
git branch --show-current          # must not be main
git status --short                 # must be clean; /prep-pr commits before calling this
```

If the tree is dirty, stop. Committing is `/prep-pr`'s job, not this command's.

## Step 2: Push

```bash
BRANCH=$(git branch --show-current)
git push -u origin HEAD:refs/heads/"$BRANCH"
git fetch origin "$BRANCH"
test "$(git rev-parse origin/"$BRANCH")" = "$(git rev-parse HEAD)"
```

A mismatch means the push silently failed. Stop and report; do not open a PR
against a stale remote branch.

## Step 3: Open the PR

Title: `<type>(#<issue>): <what changed>` matching the commit convention. Body:

```markdown
## Summary

<what this changes and why, in prose>

## Testing

<what was actually run, by gate, with results. "oracle: 562 passed, mypy clean,
ruff clean; game: gdlint clean, gdUnit4 1/1, smoke ok" beats "tests pass". If a
live LM Studio run or a windowed Godot session was used, say so and say how.>

## Notes

<anything the reviewer would otherwise have to discover: RFC decisions cited,
follow-up tickets filed, deliberate omissions>

Closes #<issue>
```

```bash
gh pr create --base main --head "$BRANCH" --title "<title>" --body "<body>"
```

Use `--draft` if requested. `Closes #N` only when the PR genuinely completes
the ticket; a partial step gets `Refs #N` so the issue survives the merge.

## Step 4: Local-CI-gated hand-off (temporary — remove when #134 closes)

The operator merges every PR in this repo; no agent runs `gh pr merge`, with
or without `--auto`.

This repository is private on a free plan, so GitHub rulesets and required
status checks are unavailable. `gh pr merge --auto` would therefore merge the
instant the PR is mergeable, before CI has run. Do not use it. And do not hand
the merge to `/review-monitor`: it approves and nudges but never merges, it
relies on auto-merge, so a PR handed to it here sits open forever (observed on
PR #31).

Every GitHub Actions run in this repo fails under the free-tier billing gate
(#134) before it reaches a real step. **That red is expected and is not a
merge blocker.** Do not run `gh pr checks --watch`, do not wait on the Actions
tab, and do not treat a failing or missing Actions check as a reason to stop
or retry — it cannot go green until #134 closes. The gate that actually holds
is a local `scripts/ci-local.sh` run, per `CLAUDE.md`'s "Merge gate" section:

```bash
shellcheck --version || uv tool install shellcheck-py
```

`ci-local.sh`'s `scripts` job needs `shellcheck` on PATH; a missing binary is
a setup error to fix, not a gate failure to report.

Run `ci-local.sh` from a worktree that already contains the merge with
`main` — never the branch in isolation — so the result is evidence about the
tree the merge will actually produce, not the branch alone:

```bash
BRANCH=$(git branch --show-current)
git fetch origin main
git worktree add ../ship-it-merge-check origin/main
cd ../ship-it-merge-check
git merge --no-edit origin/"$BRANCH"
bash scripts/ci-local.sh
cd -
git worktree remove ../ship-it-merge-check
```

A failure in any of the four jobs (`oracle`, `viewer`, `scripts`, `game`)
blocks the hand-off exactly the way a failing Actions check used to: stop and
report the failing job by name; do not paste a summary and do not retry past
the failure.

Once `ci-local.sh` is green on the merged tree, paste its summary line into
the PR body (`gh pr edit --body`) — the pasted line is the evidence a
reviewer or the operator has that the gate ran and held. That paste is
ship-it's done state for this step: the PR stays open, ready for the
operator's merge. Report back with the PR number, the gate summary line, and
the exact command for the operator to run: `gh pr merge <n> --squash
--delete-branch`.

Headless callers (`--headless`) run this step exactly the same way. There is
no `--no-wait` variant. A sentinel of `shipped` from this repo means the gate
is green and the summary is posted, not that the PR is merged — merging is
the operator's action, always reported as the next step, never taken here.

**Revert marker (#134):** when #134 closes, restore
`timeout 1800 gh pr checks --watch --fail-fast --interval 30` ahead of
the gate-summary paste, and drop the local merge-worktree procedure above. The
operator-merge hand-off does not change: this step still stops at a green
gate and a posted summary, never at `gh pr merge`.
