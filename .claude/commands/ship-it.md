# ship-it (isekai)

Ship the current branch as a PR. Invoked by `/prep-pr` Step 8, or directly.

This repo is monorepo-lite: `oracle/` (FastAPI, uv), `game/` (Godot 4.7),
`contract/` (JSON Schema + fixtures), `viewer/` (React skill-tree viewer, C5
shipped; its own README, `CLAUDE.md` and `viewer` CI job). The merge gate
(Step 4) is the interim local gate, `scripts/ci-local.sh` plus
`scripts/loop-test.sh`, while Actions minutes are out, and the PR's GitHub
Actions checks otherwise, per `CLAUDE.md`'s "Merge gate" section.
`scripts/ci-local.sh` reproduces four CI jobs locally — `oracle`, `viewer`,
`scripts`, `game`, the last also running the `contract` job's checks — kept in
step-label parity with `.github/workflows/ci.yml` by
`scripts/lib/ci_step_parity.py`; `scripts/loop-test.sh` is the twin of the
`loop` job. A PR that touches only `docs/` still passes either gate, since
none of those jobs exercise doc content, so a green run is not evidence that
doc changes themselves were reviewed for accuracy.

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

## Step 4: Merge-gate hand-off

The operator merges every PR in this repo; no agent runs `gh pr merge`, with
or without `--auto`.

This repository is private on a free plan, so GitHub rulesets and required
status checks are unavailable. `gh pr merge --auto` would therefore merge the
instant the PR is mergeable, before CI has run. Do not use it. And do not hand
the merge to `/review-monitor`: it approves and nudges but never merges, it
relies on auto-merge, so a PR handed to it here sits open forever (observed on
PR #31).

The gate is set by `CLAUDE.md`'s "Merge gate" section. While Actions minutes
are out (the `CI` jobs fail in seconds with "The job was not started because
recent account payments have failed..."), it is `scripts/ci-local.sh` plus
`scripts/loop-test.sh`, both green, and you do not wait on
`gh pr checks --watch`. Once Actions is back in force, the gate is the PR's
Actions checks: wait for them with
`timeout 1800 gh pr checks --watch --fail-fast --interval 30`. To reproduce CI
locally, `scripts/ci-local.sh` needs `shellcheck` on PATH:

```bash
shellcheck --version || uv tool install shellcheck-py
```

A missing binary is a setup error to fix, not a gate failure to report.

To check the tree the merge will actually produce rather than the branch in
isolation, run `ci-local.sh` and `loop-test.sh` from a worktree that already
contains the merge with `main`. `loop-test.sh` needs docker (`docker info`
must succeed; `scripts/db-up.sh` starts a Postgres container) and, in a fresh
worktree, `godot --headless --path game --import` first (`ci-local.sh`'s
`game` job does this too). Under the interim gate this worktree run is the
gate itself:

```bash
BRANCH=$(git branch --show-current)
docker info >/dev/null
git fetch origin main
git worktree add ../ship-it-merge-check origin/main
cd ../ship-it-merge-check
git merge --no-edit origin/"$BRANCH"
godot --headless --path game --import
bash scripts/ci-local.sh
bash scripts/loop-test.sh
cd -
git worktree remove ../ship-it-merge-check
```

While Actions is out, a failing `ci-local.sh` job or a failing `loop-test.sh`
blocks the hand-off: stop and report the failing job by name; do not retry
past the failure. Once Actions is back in force, local failures are optional
pre-check results and only a failing Actions check blocks the hand-off. A red
Actions check carrying the billing annotation is not a failure of the PR.

Once the gate is green, that is ship-it's done state for this step: both
scripts green (interim) or the PR's Actions checks green (restored). The PR
stays open, ready for the operator's merge. Report back with the PR number,
each gate component's result, and the exact command for the operator to run:
`gh pr merge <n> --squash --delete-branch`.

Headless callers (`--headless`) run this step exactly the same way. There is
no `--no-wait` variant. A sentinel of `shipped` from this repo means the gate
is green, not that the PR is merged — merging is the operator's action,
always reported as the next step, never taken here.
