#!/usr/bin/env bash
# Tests for scripts/arch-no-arm.sh, which leaves a PR touching ARCHITECTURE.md
# unarmed (#1328).
#
# Runs the script in a throwaway clone, with `gh` stubbed. By default cw's
# prep_pr_finalize.py is stubbed too, so CI (no cw install) checks only the
# script's decisions, its marker call and its disarm. To check that the real
# arm path refuses the marked branch:
#
#   REAL_FINALIZE="$HOME/.claude/scripts/prep_pr_finalize.py" \
#     bash scripts/test-arch-no-arm.sh
#
# Needs git (and python3 with REAL_FINALIZE); no network, no model, no docker.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GUARD="${REPO_ROOT}/scripts/arch-no-arm.sh"
REAL_FINALIZE="${REAL_FINALIZE:-}"

scratch="$(mktemp -d)"
scratch="$(cd "${scratch}" && pwd -P)"
trap 'rm -rf "${scratch}"' EXIT

fail() {
  printf 'arch-no-arm tests: %s\n' "$1" >&2
  if [ -f "${scratch}/err" ]; then cat "${scratch}/err" >&2; fi
  exit 1
}

# git with no identity, signing or hooks from the caller's config.
tgit() {
  git -c user.name=t -c user.email=t@t -c commit.gpgsign=false \
    -c core.hooksPath="${scratch}/no-hooks" -c init.defaultBranch=main "$@"
}

export HOME="${scratch}/home"
export GH_LOG="${scratch}/gh.log"
export GH_ALL_LOG="${scratch}/gh.all"
export GH_STATE="${scratch}/state"
export FINALIZE_LOG="${scratch}/finalize.log"
finalize="${HOME}/.claude/scripts/prep_pr_finalize.py"
mkdir -p "${scratch}/no-hooks" "${scratch}/bin" "${GH_STATE}" "${HOME}/.claude/scripts"

# --- stubs -------------------------------------------------------------------

cat >"${scratch}/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GH_LOG}"
printf '%s\n' "$*" >>"${GH_ALL_LOG}"
case "$*" in
  "pr list --head "*" --state open --json number,autoMergeRequest --jq "*)
    [ ! -e "${GH_STATE}/list-fails" ] || exit 1
    if [ -e "${GH_STATE}/armed" ]; then echo 7; fi
    ;;
  "pr merge 7 --disable-auto")
    [ ! -e "${GH_STATE}/disable-fails" ] || exit 1
    [ -e "${GH_STATE}/stays-armed" ] || rm -f "${GH_STATE}/armed"
    ;;
  "pr view 7 --json autoMergeRequest --jq "*)
    [ ! -e "${GH_STATE}/readback-fails" ] || exit 1
    if [ -e "${GH_STATE}/armed" ]; then echo true; else echo false; fi
    ;;
  "pr view 7 --json headRefName")
    printf '{"headRefName":"%s"}\n' "$(cat "${GH_STATE}/head")"
    ;;
  "pr view 7 --json baseRefName") echo '{"baseRefName":"main"}' ;;
  *) exit 1 ;;
esac
EOF
chmod +x "${scratch}/bin/gh"
export PATH="${scratch}/bin:${PATH}"

if [ -n "${REAL_FINALIZE}" ]; then
  # A symlink keeps the real script's `utils` imports resolving.
  [ -f "${REAL_FINALIZE}" ] || fail "REAL_FINALIZE=${REAL_FINALIZE} is not a file"
  ln -s "${REAL_FINALIZE}" "${finalize}"
else
  cat >"${finalize}" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FINALIZE_LOG}"
EOF
  chmod +x "${finalize}"
fi

# --- a bare origin and a clone ----------------------------------------------

origin="${scratch}/origin.git"
clone="${scratch}/clone"
tgit init -q --bare "${origin}"
tgit clone -q "${origin}" "${clone}" 2>/dev/null
mkdir -p "${clone}/.claude" "${clone}/sub"
printf 'pr:\n  auto_merge: true\n' >"${clone}/.claude/project-config.yaml"
printf 'contract\n' >"${clone}/ARCHITECTURE.md"
printf 'keep\n' >"${clone}/sub/keep"
tgit -C "${clone}" checkout -q -B main
tgit -C "${clone}" add -A
tgit -C "${clone}" commit -q -m "base"
tgit -C "${clone}" push -q origin main

# --- helpers -----------------------------------------------------------------

reset_stubs() {
  rm -f "${GH_STATE:?}"/* "${scratch}/err"
  : >"${GH_LOG}"
  : >"${FINALIZE_LOG}"
}

new_branch() {
  tgit -C "${clone}" checkout -q -B "$1" origin/main
  reset_stubs
}

commit_all() {
  tgit -C "${clone}" add -A
  tgit -C "${clone}" commit -q -m "$1"
}

edit_architecture() {
  printf 'change\n' >>"${clone}/ARCHITECTURE.md"
  commit_all "edit the contract"
}

# Runs the guard from $1 (default: the clone) and checks its exit code is $2.
expect_exit() {
  local expected="$1" dir="${2:-${clone}}" rc=0
  (cd "${dir}" && bash "${GUARD}") >"${scratch}/out" 2>"${scratch}/err" || rc=$?
  [ "${rc}" -eq "${expected}" ] ||
    fail "${case_name}: exit ${rc}, expected ${expected}"
}

marked() {
  if [ -n "${REAL_FINALIZE}" ]; then
    local status
    status="$("${finalize}" no-arm status --repo-path "${clone}" --branch "$1")" ||
      fail "${case_name}: no-arm status failed"
    grep -q '"marked": true' <<<"${status}"
  else
    grep -qxF "no-arm set --repo-path ${clone}" "${FINALIZE_LOG}"
  fi
}

expect_marked() {
  marked "$1" || fail "${case_name}: the no-arm marker was not set"
}

expect_unmarked() {
  if marked "$1"; then fail "${case_name}: the no-arm marker was set"; fi
}

expect_no_merge_call() {
  if grep -q '^pr merge' "${GH_LOG}"; then
    fail "${case_name}: called gh pr merge: $(cat "${GH_LOG}")"
  fi
}

expect_error() {
  grep -qF "$1" "${scratch}/err" || fail "${case_name}: stderr does not say '$1'"
}

# --- cases -------------------------------------------------------------------

case_name="branch not touching ARCHITECTURE.md"
new_branch plain
printf 'code\n' >"${clone}/code.txt"
commit_all "code"
expect_exit 0
expect_unmarked plain
expect_no_merge_call

case_name="a later commit edits ARCHITECTURE.md"
reset_stubs
edit_architecture
expect_exit 3
expect_marked plain
expect_no_merge_call

case_name="branch deletes ARCHITECTURE.md"
new_branch deletes
tgit -C "${clone}" rm -q ARCHITECTURE.md
commit_all "delete"
expect_exit 3
expect_marked deletes

case_name="branch renames ARCHITECTURE.md"
new_branch renames
tgit -C "${clone}" mv ARCHITECTURE.md CONTRACT.md
commit_all "rename"
expect_exit 3
expect_marked renames

case_name="run from a subdirectory"
new_branch subdir
edit_architecture
expect_exit 3 "${clone}/sub"
expect_marked subdir

case_name="touching branch with an unarmed PR"
new_branch unarmed
edit_architecture
expect_exit 3
expect_marked unarmed
expect_no_merge_call

case_name="touching branch with an armed PR"
new_branch armed
edit_architecture
touch "${GH_STATE}/armed"
expect_exit 3
expect_marked armed
grep -qxF 'pr merge 7 --disable-auto' "${GH_LOG}" ||
  fail "${case_name}: auto-merge was not disabled"
[ ! -e "${GH_STATE}/armed" ] || fail "${case_name}: still armed"

case_name="disabling auto-merge fails"
new_branch disable-fails
edit_architecture
touch "${GH_STATE}/armed" "${GH_STATE}/disable-fails"
expect_exit 1
expect_error "could not disable auto-merge on PR #7"

case_name="PR still reads armed"
new_branch stays-armed
edit_architecture
touch "${GH_STATE}/armed" "${GH_STATE}/stays-armed"
expect_exit 1
expect_error "PR #7 is still armed"

case_name="PR cannot be read back"
new_branch readback-fails
edit_architecture
touch "${GH_STATE}/armed" "${GH_STATE}/readback-fails"
expect_exit 1
expect_error "cannot read PR #7 back"

case_name="gh pr list fails"
new_branch list-fails
edit_architecture
touch "${GH_STATE}/list-fails"
expect_exit 1
expect_error "cannot list open PRs"

case_name="the marker cannot be set"
new_branch mark-fails
edit_architecture
mv "${finalize}" "${finalize}.aside"
printf '#!/usr/bin/env bash\nexit 1\n' >"${finalize}"
chmod +x "${finalize}"
touch "${GH_STATE}/armed"
expect_exit 1
expect_error "could not set the no-arm marker"
rm "${finalize}"

case_name="no finalize script anywhere"
reset_stubs
expect_exit 1
expect_error "prep_pr_finalize.py not found"
mv "${finalize}.aside" "${finalize}"

case_name="run on main"
tgit -C "${clone}" checkout -q main
reset_stubs
expect_exit 1
expect_error "needs a feature branch"

case_name="detached HEAD"
new_branch detached
edit_architecture
tgit -C "${clone}" checkout -q --detach
expect_exit 1
expect_error "needs a feature branch"

case_name="origin cannot be fetched"
new_branch no-fetch
edit_architecture
tgit -C "${clone}" remote set-url origin "${scratch}/missing.git"
expect_exit 1
expect_error "cannot fetch origin/main"
tgit -C "${clone}" remote set-url origin "${origin}"

case_name="no merge base with origin/main"
tgit -C "${clone}" checkout -q --orphan unrelated
reset_stubs
commit_all "unrelated history"
expect_exit 1
expect_error "cannot diff against origin/main"

case_name="not in a git work tree"
reset_stubs
mkdir "${scratch}/outside"
GIT_CEILING_DIRECTORIES="${scratch}" expect_exit 1 "${scratch}/outside"
expect_error "not in a git work tree"

# Across every case the script never merged and never armed.
case_name="all cases"
if grep '^pr merge' "${GH_ALL_LOG}" | grep -vxF 'pr merge 7 --disable-auto'; then
  fail "${case_name}: a gh pr merge call other than --disable-auto"
fi

# --- the real arm path (REAL_FINALIZE) ---------------------------------------

if [ -n "${REAL_FINALIZE}" ]; then
  case_name="real check-automerge-allowed on the touching branch"
  tgit -C "${clone}" checkout -q armed
  reset_stubs
  rc=0
  "${finalize}" check-automerge-allowed --repo-path "${clone}" \
    >"${scratch}/out" 2>"${scratch}/err" || rc=$?
  printf -- '--- %s: exit %s\n' "${case_name}" "${rc}"
  cat "${scratch}/out" "${scratch}/err"
  [ "${rc}" -eq 1 ] || fail "${case_name}: exit ${rc}, expected 1"
  grep -qxF false "${scratch}/out" || fail "${case_name}: did not print false"
  expect_error "no-arm marker for branch armed"

  case_name="real arm-automerge on the touching branch"
  reset_stubs
  printf 'armed' >"${GH_STATE}/head"
  head_sha="$(tgit -C "${clone}" rev-parse HEAD)"
  rc=0
  "${finalize}" arm-automerge 7 --repo-path "${clone}" --head-sha "${head_sha}" \
    >"${scratch}/out" 2>"${scratch}/err" || rc=$?
  printf -- '--- %s: exit %s\n' "${case_name}" "${rc}"
  cat "${scratch}/out" "${scratch}/err"
  [ "${rc}" -eq 3 ] || fail "${case_name}: exit ${rc}, expected 3"
  grep -qF '"status": "skipped"' "${scratch}/out" || fail "${case_name}: not skipped"
  expect_no_merge_call

  case_name="real no-arm status from a second worktree"
  tgit -C "${clone}" worktree add -q "${scratch}/wt2" -b second origin/main
  "${finalize}" no-arm status --repo-path "${scratch}/wt2" --branch armed \
    >"${scratch}/out" 2>"${scratch}/err" || fail "${case_name}: status failed"
  printf -- '--- %s\n' "${case_name}"
  cat "${scratch}/out"
  grep -qF '"marked": true' "${scratch}/out" || fail "${case_name}: not marked"

  case_name="real check-automerge-allowed on a control branch"
  new_branch control
  printf 'code\n' >"${clone}/control.txt"
  commit_all "control"
  expect_exit 0
  rc=0
  "${finalize}" check-automerge-allowed --repo-path "${clone}" \
    >"${scratch}/out" 2>"${scratch}/err" || rc=$?
  printf -- '--- %s: exit %s\n' "${case_name}" "${rc}"
  cat "${scratch}/out" "${scratch}/err"
  [ "${rc}" -eq 0 ] || fail "${case_name}: exit ${rc}, expected 0"
  grep -qxF true "${scratch}/out" || fail "${case_name}: did not print true"
fi

echo "arch-no-arm tests passed"
