#!/usr/bin/env bash
# Leaves a PR that touches ARCHITECTURE.md unarmed (CLAUDE.md "Merge gate").
# Run from the branch before pushing it and before any arm or re-arm.
# Exit 0: not touched, arming is decided as usual.
# Exit 3: touched; no-arm marker set, any armed auto-merge disabled.
# Exit 1: could not tell, mark or disarm. Do not push or arm.
# Its one `gh pr merge` call is --disable-auto, which merges and arms nothing.
set -euo pipefail

die() { printf 'arch-no-arm: %s\n' "$1" >&2; exit 1; }

root="$(git rev-parse --show-toplevel)" || die "not in a git work tree"
cd "${root}"
branch="$(git branch --show-current)"
if [ -z "${branch}" ] || [ "${branch}" = main ]; then die "needs a feature branch"; fi
git fetch -q origin main || die "cannot fetch origin/main"

touched=0
git diff --quiet --no-renames origin/main...HEAD -- ARCHITECTURE.md || touched=$?
case "${touched}" in
  0) exit 0 ;;
  1) ;;
  *) die "cannot diff against origin/main" ;;
esac

finalize=""
for candidate in .claude/scripts/prep_pr_finalize.py scripts/prep_pr_finalize.py \
  "${HOME}/.claude/scripts/prep_pr_finalize.py"; do
  if [ -f "${candidate}" ]; then finalize="${candidate}"; break; fi
done
[ -n "${finalize}" ] || die "prep_pr_finalize.py not found"
"${finalize}" no-arm set --repo-path "${root}" >/dev/null || die "could not set the no-arm marker"

armed="$(gh pr list --head "${branch}" --state open --json number,autoMergeRequest \
  --jq '.[] | select(.autoMergeRequest != null) | .number')" || die "cannot list open PRs"
if [ -n "${armed}" ]; then
  while read -r pr; do
    gh pr merge "${pr}" --disable-auto || die "could not disable auto-merge on PR #${pr}"
    still="$(gh pr view "${pr}" --json autoMergeRequest --jq '.autoMergeRequest != null')" ||
      die "cannot read PR #${pr} back"
    [ "${still}" = false ] || die "PR #${pr} is still armed"
  done <<<"${armed}"
fi
printf 'arch-no-arm: %s touches ARCHITECTURE.md; leave it unarmed for the operator\n' "${branch}" >&2
exit 3
