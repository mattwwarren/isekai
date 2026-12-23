# ship-it (isekai)

Ship the current branch as a PR. Invoked by `/prep-pr` Step 8, or directly.

This repo is monorepo-lite: `oracle/` (FastAPI, uv), `game/` (Godot 4.7),
`contract/` (JSON Schema + fixtures), `viewer/` (React skill-tree viewer, C5
shipped; its own README, `CLAUDE.md` and `viewer` CI job). The merge gate
(Step 4) is the PR's GitHub Actions checks, per `CLAUDE.md`'s "Merge gate"
section. `scripts/ci-local.sh` reproduces four CI jobs locally — `oracle`,
`viewer`, `scripts`, `game`, the last also running the `contract` job's checks —
kept in step-label parity with `.github/workflows/ci.yml` by
`scripts/lib/ci_step_parity.py`; `scripts/loop-test.sh` is the twin of the
`loop` job. A PR that touches only `docs/` still passes the gate, since none of
those jobs exercise doc content, so a green run is not evidence that doc changes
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

## Step 4: Merge-gate hand-off

The operator merges every PR in this repo; no agent runs `gh pr merge`, with
or without `--auto`.

The ruleset on `main` requires every `CI` job to pass but no approving review,
and the repository allows auto-merge. `gh pr merge --auto` would therefore
merge as soon as the checks pass, without the operator. Do not use it. And do
not hand the merge to `/review-monitor`: it approves and nudges but never
merges, it relies on auto-merge, so a PR handed to it here sits open forever
(observed on PR #31).

The gate is set by `CLAUDE.md`'s "Merge gate" section: the PR's Actions checks.
Wait for them:

```bash
timeout 1800 gh pr checks <n> --watch --fail-fast --interval 30
```

A failing check blocks the hand-off: stop and report the failing job by name;
do not retry past the failure.

Local runs are an optional pre-check. `scripts/ci-local.sh` needs `shellcheck`
on PATH:

```bash
shellcheck --version || uv tool install shellcheck-py
```

A missing binary is a setup error to fix, not a gate failure to report.

To check the tree the merge will actually produce rather than the branch in
isolation, run `ci-local.sh` and `loop-test.sh` from a worktree that already
contains the merge with `main`. `loop-test.sh` needs docker (`docker info` must
succeed; `scripts/db-up.sh` starts a Postgres container) and, in a fresh
worktree, `godot --headless --path game --import` first (`ci-local.sh`'s `game`
job does this too):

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

Once the PR's Actions checks are green, that is ship-it's done state for this
step. The PR stays open, ready for the operator's merge. Report back with the
PR number, each check's result, and the exact command for the operator to run:
`gh pr merge <n> --squash --delete-branch`.

Headless callers (`--headless`) run this step exactly the same way. There is
no `--no-wait` variant. A sentinel of `shipped` from this repo means the gate
is green, not that the PR is merged — merging is the operator's action,
always reported as the next step, never taken here.
