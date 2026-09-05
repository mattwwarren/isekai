# ship-it (isekai)

Ship the current branch as a PR. Invoked by `/prep-pr` Step 8, or directly.

This repo is monorepo-lite: `oracle/` (FastAPI, uv), `game/` (Godot 4.7),
`contract/` (JSON Schema + fixtures), `viewer/` (not started). Root CI
(`.github/workflows/ci.yml`) runs two jobs, `oracle` and `game`. A PR that
touches only `docs/` or `scripts/` still gets green checks, so CI passing is
not evidence that shell or doc changes were exercised.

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

## Step 4: CI-gated merge

This repository is private on a free plan, so GitHub rulesets and required
status checks are unavailable. `gh pr merge --auto` would therefore merge the
instant the PR is mergeable, before CI has run. Do not use it. And do not hand
the merge to `/review-monitor`: it approves and nudges but never merges, it
relies on auto-merge, so a PR handed to it here sits open forever (observed on
PR #31). Gate the merge on checks explicitly, inline, in this step:

```bash
timeout 1800 gh pr checks --watch --fail-fast --interval 30
gh pr merge --squash --delete-branch
```

`gh pr checks --watch` exits non-zero if any check fails. On failure, stop and
report the failing job by name; do not merge and do not retry the merge. If the
30-minute timeout expires with checks still pending, report the PR URL and
which checks are pending as a BLOCK; do not merge. The game job downloads and
caches the Godot binary on a cache miss, so the first run after a Godot version
bump takes a few extra minutes.

Headless callers (`--headless`) run this step exactly the same way. There is no
`--no-wait` variant. A sentinel of `shipped` from this repo means the PR is
merged, not merely opened.
