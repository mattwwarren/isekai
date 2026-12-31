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

First run the `ARCHITECTURE.md` check, so an armed PR is disarmed before the
new commit reaches it:

```bash
arch=0; bash scripts/arch-no-arm.sh || arch=$?
[ "$arch" -eq 0 ] || [ "$arch" -eq 3 ] || { echo "BLOCK: arch-no-arm.sh failed; not pushing" >&2; exit 1; }
```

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

## Step 4: Arm auto-merge

This repo merges on green required checks (`CLAUDE.md` "Merge gate"). You may
arm auto-merge on an ordinary PR through `prep_pr_finalize.py arm-automerge`,
as below. No agent runs a direct `gh pr merge`, with or without `--auto`, on
any PR in this repo.

A PR that touches `ARCHITECTURE.md` is neither armed nor merged by an agent;
the operator merges it. `scripts/arch-no-arm.sh` leaves it unarmed through
cw's `no-arm` marker. Run it before any arm or re-arm; the known gap is
described in `CLAUDE.md`. Skip arming for a `--draft` PR.

```bash
PR_NUMBER=$(gh pr view --json number -q .number)
REPO_ROOT=$(git rev-parse --show-toplevel)
HEAD_SHA=$(git rev-parse HEAD)
FINALIZE="$REPO_ROOT/.claude/scripts/prep_pr_finalize.py"
[ -f "$FINALIZE" ] || FINALIZE="$HOME/.claude/scripts/prep_pr_finalize.py"

arch=0; bash "$REPO_ROOT/scripts/arch-no-arm.sh" || arch=$?
case "$arch" in
  0) ;;
  3) echo "PR #$PR_NUMBER touches ARCHITECTURE.md: unarmed, the operator merges it." ;;
  *) echo "BLOCK: arch-no-arm.sh failed for PR #$PR_NUMBER; not arming" >&2; exit 1 ;;
esac

if [ "$arch" -eq 0 ]; then
  gate=0; "$FINALIZE" check-automerge-allowed --repo-path "$REPO_ROOT" || gate=$?
  case "$gate" in
    0)
      arm=0; "$FINALIZE" arm-automerge "$PR_NUMBER" --repo-path "$REPO_ROOT" --head-sha "$HEAD_SHA" || arm=$?
      case "$arm" in
        0) ;;
        3) echo "arm refused (reason above); PR #$PR_NUMBER left open" ;;
        *) echo "BLOCK: arm-automerge exit $arm for PR #$PR_NUMBER" >&2; exit 1 ;;
      esac ;;
    1) echo "arming refused (reason above); PR #$PR_NUMBER left open" ;;
    *) echo "BLOCK: check-automerge-allowed exit $gate" >&2; exit 1 ;;
  esac
fi
```

A refusal is not a failure: report the reason printed on stderr. Never work
around it with `gh pr merge`, and never release a hold or marker.

The gate is set by `CLAUDE.md`'s "Merge gate" section: the PR's Actions checks.
Wait for them:

```bash
timeout 1800 gh pr checks <n> --watch --fail-fast --interval 30
```

A failing check blocks the hand-off: stop and report the failing job by name;
do not retry past the failure. A PR armed here stays pending on a red check and
merges when a later push turns the checks green.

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

Done state: the PR is MERGED, or armed with green or pending checks, or
deliberately unarmed. Report the PR number, each check's result and which of
the three it is. For an unarmed `ARCHITECTURE.md` PR, tell the operator that
the merge is theirs, with the command only the operator runs:
`gh pr merge <n> --squash --delete-branch`.

`/review-monitor` does not merge, but after a fix it can re-arm a PR whose
auto-merge is off when the last `auto_merge_disabled` event has no actor or a
bot actor. A PR that was never armed has no such event, so handing it over does
not keep it unarmed. For an `ARCHITECTURE.md` PR, the `no-arm` marker in this
clone is what stops that re-arm: run `scripts/arch-no-arm.sh` before handing
the PR over, and again before any re-arm. A PR the script disarmed also carries
a disable event under the operator's account, which `/review-monitor` treats as
a deliberate hold.

Headless callers (`--headless`) run this step the same way. There is no
`--no-wait` variant. A sentinel of `shipped` means the PR exists, not that it
is merged.
