#!/usr/bin/env bash
# Focused tests for the per-worktree Godot user data dir (#898).
#
# Godot resolves `user://` to `$XDG_DATA_HOME/godot/app_userdata/isekai`, and
# gdUnit4 keeps its scratch files in `user://tmp`, so two checkouts running
# their suites at once used to share (and wipe) each other's files. The
# headless test launchers now hand Godot a per-worktree XDG_DATA_HOME from
# scripts/lib/godot_user_dir.sh. These tests check the helper in a throwaway
# repo with a second worktree, that the real Godot moves `user://` when
# XDG_DATA_HOME moves, and that each launcher passes its checkout's dir.
#
# Needs godot (GODOT, default `godot`) and git; no model, no docker.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/godot_user_dir.sh
. "${REPO_ROOT}/scripts/lib/godot_user_dir.sh"

GODOT="${GODOT:-godot}"
GODOT_BIN="$(command -v "${GODOT}")" || {
  echo "godot user dir: godot not found (GODOT=${GODOT})" >&2
  exit 1
}

# The caller's override would mask every default-path assertion below.
unset ISEKAI_GODOT_DATA_HOME

scratch="$(mktemp -d)"
scratch="$(cd "${scratch}" && pwd -P)"
trap 'rm -rf "${scratch}"' EXIT

fail() {
  printf 'godot user dir: %s\n' "$1" >&2
  exit 1
}

# git with no identity, signing or hooks from the caller's config.
tgit() {
  git -c user.name=t -c user.email=t@t -c commit.gpgsign=false \
    -c core.hooksPath="${scratch}/no-hooks" -c init.defaultBranch=main "$@"
}

# --- (a) the helper, in a throwaway repo with a second worktree -------------

main="${scratch}/main"
wt2="${scratch}/wt2"
mkdir -p "${scratch}/no-hooks" "${main}"
tgit -C "${main}" init -q
cp -R "${REPO_ROOT}/scripts" "${main}/scripts"
tgit -C "${main}" add scripts
tgit -C "${main}" commit -q -m "scripts"
tgit -C "${main}" worktree add -q "${wt2}" -b b2

home_main="$(isekai_godot_data_home "${main}")"
home_wt2="$(isekai_godot_data_home "${wt2}")"
[ -n "${home_main}" ] || fail "empty data home for the main checkout"
[ -n "${home_wt2}" ] || fail "empty data home for the second worktree"
[ "${home_main}" != "${home_wt2}" ] ||
  fail "main and the second worktree share ${home_main}"

# Godot creates the dir on demand; once it exists it must stay invisible to
# git in both checkouts (it lives in the git dir, not the working tree).
mkdir -p "${home_main}" "${home_wt2}"
for checkout in "${main}" "${wt2}"; do
  status="$(git -C "${checkout}" status --porcelain)"
  [ -z "${status}" ] || fail "data home shows in git status of ${checkout}: ${status}"
done

# The default root is $PWD.
[ "$(cd "${wt2}" && isekai_godot_data_home)" = "${home_wt2}" ] ||
  fail "no-argument call from the second worktree did not use \$PWD"

# The override is honored verbatim, over the git path.
[ "$(ISEKAI_GODOT_DATA_HOME=/x/y isekai_godot_data_home "${main}")" = "/x/y" ] ||
  fail "ISEKAI_GODOT_DATA_HOME was not honored verbatim"

# A plain directory (a source tarball, say) falls back under TMPDIR. The
# ceiling stops git from walking up into whatever repo holds the scratch dir.
plain_a="${scratch}/plain-a"
plain_b="${scratch}/plain-b"
mkdir -p "${plain_a}" "${plain_b}" "${scratch}/tmpdir"
fallback() {
  GIT_CEILING_DIRECTORIES="${scratch}" TMPDIR="${scratch}/tmpdir" \
    isekai_godot_data_home "$1"
}
fb_a="$(fallback "${plain_a}")" || fail "fallback exited non-zero"
fb_a_again="$(fallback "${plain_a}")"
fb_b="$(fallback "${plain_b}")"
[ -n "${fb_a}" ] || fail "empty fallback for a non-git dir"
case "${fb_a}" in
  "${scratch}/tmpdir/"*) ;;
  *) fail "fallback ${fb_a} is not under TMPDIR ${scratch}/tmpdir" ;;
esac
[ "${fb_a}" = "${fb_a_again}" ] || fail "fallback is not stable: ${fb_a} then ${fb_a_again}"
[ "${fb_a}" != "${fb_b}" ] || fail "two non-git roots share the fallback ${fb_a}"

# --- (b) the real Godot moves user:// with XDG_DATA_HOME ---------------------

# A minimal project named like the game, whose script prints user://'s path.
make_probe() {
  mkdir -p "$1"
  cat >"$1/project.godot" <<'EOF'
config_version=5

[application]

config/name="isekai"
EOF
  cat >"$1/probe.gd" <<'EOF'
extends SceneTree


func _initialize() -> void:
	print("USER_DIR=" + OS.get_user_data_dir())
	quit(0)
EOF
}

probe_user_dir() {
  local root="$1" probe="$2"
  env XDG_DATA_HOME="${root}" "${GODOT_BIN}" --headless --path "${probe}" \
    -s res://probe.gd 2>&1 | sed -n 's/^USER_DIR=//p' | tail -n 1
}

make_probe "${scratch}/probe"
dir_a="$(probe_user_dir "${scratch}/a" "${scratch}/probe")"
dir_b="$(probe_user_dir "${scratch}/b" "${scratch}/probe")"
dir_nested="$(probe_user_dir "${scratch}/c/new/deep" "${scratch}/probe")"
[ -n "${dir_a}" ] && [ -n "${dir_b}" ] && [ -n "${dir_nested}" ] ||
  fail "godot printed no USER_DIR (a='${dir_a}' b='${dir_b}' nested='${dir_nested}')"
[ "${dir_a}" != "${dir_b}" ] || fail "two XDG_DATA_HOME roots gave the same user dir ${dir_a}"
case "${dir_a}" in "${scratch}/a/"*) ;; *) fail "user dir ${dir_a} is not under ${scratch}/a" ;; esac
case "${dir_b}" in "${scratch}/b/"*) ;; *) fail "user dir ${dir_b} is not under ${scratch}/b" ;; esac
case "${dir_nested}" in
  "${scratch}/c/new/deep/"*) ;;
  *) fail "user dir ${dir_nested} is not under the nested root" ;;
esac

# --- (c) the launchers hand Godot their checkout's dir -----------------------

# game-tests.sh, concurrently from both checkouts, against the real Godot. The
# wrapper ignores game-tests.sh's arguments and runs the probe instead; each
# run gets its own probe project so the two never share its .godot/.
cat >"${scratch}/godot-probe" <<'EOF'
#!/usr/bin/env bash
exec "${REAL_GODOT}" --headless --path "${PROBE_DIR}" -s res://probe.gd
EOF
chmod +x "${scratch}/godot-probe"
make_probe "${scratch}/probe-main"
make_probe "${scratch}/probe-wt2"

(cd "${main}" && REAL_GODOT="${GODOT_BIN}" PROBE_DIR="${scratch}/probe-main" \
  GODOT="${scratch}/godot-probe" scripts/game-tests.sh -a tests/x.gd \
  >"${scratch}/out-main" 2>&1) &
pid_main=$!
(cd "${wt2}" && REAL_GODOT="${GODOT_BIN}" PROBE_DIR="${scratch}/probe-wt2" \
  GODOT="${scratch}/godot-probe" scripts/game-tests.sh -a tests/x.gd \
  >"${scratch}/out-wt2" 2>&1) &
pid_wt2=$!
wait "${pid_main}" || fail "game-tests.sh in main failed: $(cat "${scratch}/out-main")"
wait "${pid_wt2}" || fail "game-tests.sh in wt2 failed: $(cat "${scratch}/out-wt2")"

user_main="$(sed -n 's/^USER_DIR=//p' "${scratch}/out-main" | tail -n 1)"
user_wt2="$(sed -n 's/^USER_DIR=//p' "${scratch}/out-wt2" | tail -n 1)"
[ -n "${user_main}" ] || fail "no USER_DIR from game-tests.sh in main: $(cat "${scratch}/out-main")"
[ -n "${user_wt2}" ] || fail "no USER_DIR from game-tests.sh in wt2: $(cat "${scratch}/out-wt2")"
[ "${user_main}" != "${user_wt2}" ] ||
  fail "concurrent game-tests.sh runs shared ${user_main}"
[ "${user_main}" = "${home_main}/godot/app_userdata/isekai" ] ||
  fail "game-tests.sh in main used ${user_main}, expected ${home_main}/godot/app_userdata/isekai"
[ "${user_wt2}" = "${home_wt2}/godot/app_userdata/isekai" ] ||
  fail "game-tests.sh in wt2 used ${user_wt2}, expected ${home_wt2}/godot/app_userdata/isekai"

# A stub that records the XDG_DATA_HOME it was given, then fails.
cat >"${scratch}/godot-stub" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${XDG_DATA_HOME-unset}" >>"${OUT}"
exit 3
EOF
chmod +x "${scratch}/godot-stub"

# Runs launcher $2 (with args $3...) from checkout $1 against the stub and
# prints every XDG_DATA_HOME it recorded. The launcher must fail (the stub
# exits 3); ISEKAI_GODOT_DATA_HOME passes through if the caller set it.
record() {
  local checkout="$1" out
  shift
  out="$(mktemp "${scratch}/record.XXXXXX")"
  # The launcher exits non-zero by design, so it is tested, not left to set -e.
  if (cd "${checkout}" && OUT="${out}" GODOT="${scratch}/godot-stub" "$@" \
    >/dev/null 2>&1); then
    fail "$1 exited 0 against a failing godot"
  fi
  cat "${out}"
}

expect_all() {
  local label="$1" expected="$2" recorded="$3" line
  [ -n "${recorded}" ] || fail "${label}: godot was never called"
  while IFS= read -r line; do
    [ "${line}" = "${expected}" ] ||
      fail "${label}: godot got XDG_DATA_HOME=${line}, expected ${expected}"
  done <<<"${recorded}"
}

# Every `recorded=$(record ...)` stands alone so set -e sees a failed record.
for checkout in "${main}" "${wt2}"; do
  expected="$(isekai_godot_data_home "${checkout}")"
  recorded="$(record "${checkout}" scripts/game-tests.sh -a tests/x.gd)"
  # The --import call and the final exec.
  [ "$(printf '%s\n' "${recorded}" | wc -l)" -eq 2 ] ||
    fail "game-tests.sh in ${checkout}: expected 2 godot calls, got: ${recorded}"
  expect_all "game-tests.sh in ${checkout}" "${expected}" "${recorded}"
  recorded="$(record "${checkout}" scripts/gameplay-test.sh)"
  expect_all "gameplay-test.sh in ${checkout}" "${expected}" "${recorded}"
  recorded="$(record "${checkout}" scripts/soak-game-tests.sh 1 tests/x.gd)"
  expect_all "soak-game-tests.sh in ${checkout}" "${expected}" "${recorded}"
done

override="${scratch}/override"
for launcher in "scripts/game-tests.sh -a tests/x.gd" scripts/gameplay-test.sh \
  "scripts/soak-game-tests.sh 1 tests/x.gd"; do
  read -r -a launcher_cmd <<<"${launcher}"
  recorded="$(ISEKAI_GODOT_DATA_HOME="${override}" record "${wt2}" "${launcher_cmd[@]}")"
  expect_all "${launcher_cmd[0]} with ISEKAI_GODOT_DATA_HOME" "${override}" "${recorded}"
done

# loop-test.sh needs docker and the oracle, so this is a source check only
# (weak): its one Godot launch gets the dir, scoped to that command.
grep -qE '^\. "\$\{REPO_ROOT\}/scripts/lib/godot_user_dir\.sh"$' "${REPO_ROOT}/scripts/loop-test.sh" ||
  fail "loop-test.sh does not source scripts/lib/godot_user_dir.sh"
grep -qE '^isekai_run_foreground env XDG_DATA_HOME="\$\(isekai_godot_data_home "\$\{REPO_ROOT\}"\)" "\$\{GODOT\}" ' \
  "${REPO_ROOT}/scripts/loop-test.sh" ||
  fail "loop-test.sh does not launch godot with env XDG_DATA_HOME=..."

# No launcher exports XDG_DATA_HOME script-wide: uv and every other tool they
# run would then read and write a data dir that is not the user's.
for script in game-tests.sh gameplay-test.sh loop-test.sh soak-game-tests.sh ci-local.sh; do
  if grep -nE '(^|[^[:alnum:]_])export[[:space:]]+([^#]*[[:space:]])?XDG_DATA_HOME' \
    "${REPO_ROOT}/scripts/${script}"; then
    fail "scripts/${script} exports XDG_DATA_HOME"
  fi
done

echo "godot user dir tests passed"
