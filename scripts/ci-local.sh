#!/usr/bin/env bash
# Local CI mirror -- reproduces the oracle, viewer, scripts and game CI jobs
# locally. Runs the same steps as .github/workflows/ci.yml, in the same
# order, for those jobs. scripts/lib/ci_step_parity.py
# checks that this file's step labels still match ci.yml's before any job
# runs, so the two cannot drift silently.
#
# The game job's "Verify bundled runtime contract", "gdlint" and
# "gdformat --check" steps run as single-quoted `bash -c` scripts on purpose,
# so REPO_ROOT expands inside the child (via its exported value) rather than
# here. Both .gd file-selection steps pipe `git ls-files -z` into
# `xargs -0 -r` rather than using command substitution, avoiding the
# word-splitting hazard shellcheck's SC2046 would otherwise flag.
# shellcheck disable=SC2016
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export REPO_ROOT
GODOT="${GODOT:-godot}"
# The direct godot steps below get this worktree's own user:// (#898), passed
# per command with `env`, never exported: uv runs here too. game-tests.sh and
# gameplay-test.sh resolve the same dir themselves.
# shellcheck source=scripts/lib/godot_user_dir.sh
. "${REPO_ROOT}/scripts/lib/godot_user_dir.sh"
GODOT_DATA_HOME="$(isekai_godot_data_home "${REPO_ROOT}")"
ALL_JOBS=(oracle viewer scripts game)

is_valid_job() {
  local job="$1" candidate
  for candidate in "${ALL_JOBS[@]}"; do
    [[ "${candidate}" == "${job}" ]] && return 0
  done
  return 1
}

usage() {
  cat >&2 <<'USAGE'
usage: scripts/ci-local.sh [oracle|viewer|scripts|game]

Reproduces the oracle, viewer, scripts and game CI jobs locally, running the
same steps as .github/workflows/ci.yml in the same order. With no argument,
runs all four jobs in ci.yml's own order (oracle, viewer, scripts, game).
With one job name, runs just that job.
USAGE
}

# Deliberately no internal try/catch: job functions chain their run_step calls
# with `&&`, so the first failing step aborts the rest of that job function
# and its nonzero status propagates up to the caller -- the same fail-fast
# semantics a single real GitHub Actions job has.
run_step() { local job="$1" label="$2"; shift 2; [[ "${1:-}" == "--" ]] && shift; printf -- '-- [%s] %s\n' "$job" "$label"; "$@"; }

run_parity_check() {
  if ! uv tool run --with pyyaml python3 "${REPO_ROOT}/scripts/lib/ci_step_parity.py"; then
    echo "ci-local.sh: step parity check failed -- ci-local.sh and .github/workflows/ci.yml have drifted; see the MISMATCH lines above" >&2
    exit 2
  fi
}

run_oracle_job() {
  (
    cd "${REPO_ROOT}/oracle" &&
      run_step oracle "Sync dependencies" -- uv sync --frozen &&
      run_step oracle "pytest" -- uv run pytest --durations=15 &&
      run_step oracle "ruff check" -- uv run ruff check &&
      run_step oracle "ruff format --check" -- uv run ruff format --check &&
      run_step oracle "mypy" -- uv run mypy --strict isekai_oracle &&
      run_step oracle "Contract fixture matrix" -- uv run python -m isekai_oracle.contract.dump_matrix --out contract-results.json
  )
}

run_viewer_job() {
  (
    cd "${REPO_ROOT}/viewer" &&
      run_step viewer "Install dependencies" -- npm ci &&
      run_step viewer "biome" -- npm run lint &&
      run_step viewer "typecheck" -- npm run typecheck &&
      run_step viewer "vitest" -- npm run test -- --run &&
      run_step viewer "build" -- npm run build
  )
}

run_scripts_job() {
  (
    cd "${REPO_ROOT}" &&
      run_step scripts "shellcheck" -- shellcheck scripts/*.sh scripts/lib/*.sh &&
      run_step scripts "database guard tests" -- bash "${REPO_ROOT}/scripts/test-db-url.sh" &&
      run_step scripts "demo banner tests" -- bash "${REPO_ROOT}/scripts/test-demo-banner.sh" &&
      run_step scripts "site page tests" -- bash "${REPO_ROOT}/scripts/test-site.sh" &&
      run_step scripts "merge policy tests" -- bash "${REPO_ROOT}/scripts/test-arch-no-arm.sh"
  )
}

# ci.yml's "Verify bundled runtime contract" and "gdlint" steps each chain two
# commands; run_step forwards its trailing args to a single command, so each
# runs as its own `bash -c` script rather than a wrapper function shellcheck
# can't prove is reachable through run_step's `"$@"` indirection.
run_game_job() {
  (
    cd "${REPO_ROOT}" &&
      # Single-quoted on purpose (SC2016, disabled file-wide above): expands
      # inside the bash -c child via its exported REPO_ROOT, not here.
      run_step game "Verify bundled runtime contract" -- bash -c '"${REPO_ROOT}/scripts/sync-game-contract.sh" && git -C "${REPO_ROOT}" diff --exit-code -- game/contract' &&
      run_step game "gdlint" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/tests/*" ":!game/addons/*" | xargs -0 -r gdlint && cd "${REPO_ROOT}/game/tests" && gdlint .' &&
      run_step game "gdformat --check" -- bash -c 'git -C "${REPO_ROOT}" ls-files -z -- "game/*.gd" ":!game/addons/*" | xargs -0 -r gdformat --check' &&
      run_step game "Import Godot project" -- env XDG_DATA_HOME="${GODOT_DATA_HOME}" "${GODOT}" --headless --path game --import &&
      run_step game "Headless smoke script" -- env XDG_DATA_HOME="${GODOT_DATA_HOME}" "${GODOT}" --headless --path game -s smoke_test.gd &&
      run_step game "Godot user data dir tests" -- env GODOT="${GODOT}" bash "${REPO_ROOT}/scripts/test-godot-user-dir.sh" &&
      run_step game "gdUnit4" -- env GODOT="${GODOT}" "${REPO_ROOT}/scripts/game-tests.sh" &&
      run_step game "Commitment practice room" -- env GODOT="${GODOT}" "${REPO_ROOT}/scripts/build-commitment.sh" verify &&
      run_step game "Full-run gameplay integration" -- "${REPO_ROOT}/scripts/gameplay-test.sh" &&
      run_step game "Contract fixture matrix" -- env XDG_DATA_HOME="${GODOT_DATA_HOME}" "${GODOT}" --headless --path game -s contract_matrix_dump.gd &&
      run_step game "ruff check contract/scripts" -- uv tool run ruff check contract/scripts &&
      run_step game "mypy --strict contract/scripts" -- uv tool run mypy --strict --config-file contract/pyproject.toml contract/scripts &&
      run_step game "Unit test the drift detector" -- python3 -m unittest contract/scripts/test_diff_fixture_matrix.py &&
      run_step game "Diff fixture matrices" -- python3 contract/scripts/diff_fixture_matrix.py oracle/contract-results.json game/reports/contract-results.json
  )
}

main() {
  local requested_jobs=()

  case "$#" in
    0)
      requested_jobs=("${ALL_JOBS[@]}")
      ;;
    1)
      if is_valid_job "$1"; then
        requested_jobs=("$1")
      else
        usage
        exit 2
      fi
      ;;
    *)
      usage
      exit 2
      ;;
  esac

  run_parity_check

  local failed=()
  local job
  # Every requested job runs regardless of an earlier one's outcome -- this
  # mirrors independent parallel GitHub Actions jobs, not a single pipeline.
  for job in "${requested_jobs[@]}"; do
    if case "${job}" in
      oracle) run_oracle_job ;;
      viewer) run_viewer_job ;;
      scripts) run_scripts_job ;;
      game) run_game_job ;;
    esac; then
      printf 'PASS: %s\n' "${job}"
    else
      printf 'FAIL: %s\n' "${job}"
      failed+=("${job}")
    fi
  done

  [ "${#failed[@]}" -eq 0 ]
}

if main "$@"; then
  exit 0
else
  exit 1
fi
