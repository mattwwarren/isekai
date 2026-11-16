# isekai (異世界)

A top-down soulsborne descent where every skill a player has was invented by
an LLM from the way that player actually plays. No skill points, no designed
tree. Social verbs are combat verbs, so the game is beatable without a strike.

Read [ARCHITECTURE.md](ARCHITECTURE.md) before designing anything. It is the
contract: every standing `D-*` decision as a one-paragraph principle grouped by
concern, and what plan reviews check proposals against. Cite `D-*` ids when a
choice depends on one. Open an RFC —
[0001](docs/rfcs/0001-skill-engine-and-sandbox.md) first — only for the full
rationale behind a decision that came from one.

A `D-*` id is added, reworded, or renamed only in a pull request that touches
`ARCHITECTURE.md`, with the operator's approval, and the operator merges it.
There is no branch protection to enforce that, so it is a rule of conduct: never
merge a pull request that touches `ARCHITECTURE.md`, never commit to it on main,
and never write a `confirmed by the operator` line the operator did not give you
— the merge is the confirmation. A decision found while
implementing or playtesting is recorded there directly with its date and
evidence; it does not need an RFC, and it does not become the contract by being
written into an RFC, a README, a playtest report, or the code. If the work in
front of you settles something a later plan would need to know, say so and
propose the entry — never mint it on the way past.

## Layout

- `contract/` — JSON Schema and golden fixtures for Event, Motif, Effect,
  Skill, Floor. The one source of truth both processes validate against.
- `oracle/` — Python service (from `fastapi-template`; Copier answers scoped
  here). Owns motif detection, invention, validation, balance, floors,
  personas, persistence. Never on the frame hot path.
- `game/` — Godot 4.7 project. Owns the real-time simulation and emits
  events. Server-authoritative from the first commit (D-AUTH). What a player
  plays is turn-based: an authority-owned clock pauses that simulation at each
  decision (D-TURN).
- `viewer/` — browser skill-tree viewer (from `react-template`; C5 shipped).
- `docs/rfcs/` — RFCs in the `cw sprint` format (`TEMPLATE.md`).
- `docs/lore/` — the world bible. Reference material for screens, personas,
  and oracle prompts; never a contract, never a gate. Read
  `0002-the-prompt-register.md` before editing an oracle prompt.
- `docs/playtests/` — dated playtest reports and the capture runbook. Evidence
  for a decision, never the decision.
- `docs/evaluations/` — dated model and prompt evaluations with their captures.
  `README.md` there is the rubric every claim about generated output is
  reported against: schema-valid is not engine-valid, engine-valid is not
  balanced, and balanced is not implemented or reachable.
- `docs/glossary.md` — the plain word for each concept and the words retired
  from screens (D-PLAIN, RFC 0018); not lore. Its data is
  `game/tests/fixtures/plain_words.json` and its sweep is
  `game/tests/test_plain_words.gd`.

Each subdir keeps its own tooling; nothing at the repo root but docs and
cross-cutting config.

## Deployment model

isekai is single-tenant. One oracle process serves one world, and one
database holds that world: D-WHEEL (ARCHITECTURE.md) says "A world is the
oracle instance's one world". There are no tenants. `oracle/` still carries
the fastapi-template's organization, membership and document code, but nothing
the game stores references an organization. So:

- A schema or data migration runs over the whole database, by design. There
  is no tenant to scope it to.
- A setting that changes generated floors (`ISEKAI_SPAWN_ATTRIBUTES`) is a
  deployment switch for the instance, not a per-tenant rollout.
- Per-tenant gating, tenant allowlists and tenant-scoped shadow modes are not
  applicable. A review finding that asks for one is settled by citing this
  section. Tenant-free data-safety asks (a dry run, an audit row, a rollback
  path) are not waived.
- The mixed-version risk is between the game build and the oracle build. The
  reader-first deploy order covers it: ship the oracle on every instance
  before any game build that sends the new field (`contract/README.md`,
  "Capabilities on hello", "Rolling deploy").

## Non-negotiables

- Verbs are fixed (thirteen, D-VERBS). The model invents skills and effects
  only inside the Effect grammar. Anything outside it is a validation failure.
- No test hits a model. Recorded fixtures only (D-LLM).
- Both sides round-trip `contract/fixtures/` in CI. Drift is a failure.

## Merge gate

This repo has no branch protection. The standing merge gate is a green set of
Actions checks on the PR: every job in the `CI` workflow
(`.github/workflows/ci.yml` — `oracle`, `viewer`, `scripts`, `game`, `loop`,
`contract`). `scripts/ci-local.sh` reproduces the `oracle`, `viewer`,
`scripts` and `game` jobs locally, in step parity with `ci.yml`; the
`contract` job's checks are the tail of its `game` job, so only `loop` has no
twin there. `scripts/ci-local.sh` requires `shellcheck` on PATH; provision it
with `uv tool install shellcheck-py`.

Interim gate, while the account's Actions minutes are exhausted. No workflow
job starts, so the Actions gate cannot be met. The merge gate is then both
`scripts/ci-local.sh` and `scripts/loop-test.sh`, each green, run from a
worktree that already contains the merge with main. `loop-test.sh` is the
local twin of the `loop` job. It needs docker (`scripts/db-up.sh` starts a
Postgres container), plus `uv`, `curl` and `godot` on PATH. In a fresh
worktree run `godot --headless --path game --import` first, unless
`ci-local.sh` already ran there. `SKIP_DB_UP=1` is CI-only and refused
locally; if port 5432 is busy, use `HOST_PORT=5433` (README "Run the loop
test"). The Postgres container name is fixed, so concurrent worktrees share
one container. Every local loop run recreates `LOOP_DB_NAME` empty (#1122), so
concurrent worktrees need distinct `LOOP_DB_NAME` and `ORACLE_PORT` values.

Actions is back in force when `gh pr checks <n>` shows the `CI` jobs pending
or passing, not all failing in seconds with "The job was not started because
recent account payments have failed...". From then on the Actions checks are
the gate again and the two scripts are an optional pre-check. Until then a
red Actions check carrying that billing annotation is not a code failure, and
a green local run does not make it one; any other red check still blocks.

The operator merges every PR in this repo; no agent runs `gh pr merge`, with
or without `--auto` — see `.claude/commands/ship-it.md` Step 4.

## Toolchain

- Godot: `~/.local/bin/godot` (4.7.2 stable official). Headless runs need no
  editor. Lint: `gdformat` (uv tool). `gdlint` runs in two passes since
  `game/tests/.gdlintrc` relaxes `max-public-methods` for gdUnit4's
  public-by-discovery test suites (`game/` root keeps the ceiling at 20):
  `find game -name '*.gd' -not -path 'game/tests/*' -not -path 'game/addons/*' | xargs gdlint`
  then `cd game/tests && gdlint .`. Tests: gdUnit4, headless.
- gdUnit4 must be run as `scripts/game-tests.sh` (add `-a tests/<suite>.gd`
  for one suite). It imports the project first, so a `class_name` from a fresh
  checkout or a merge resolves, then runs
  `godot --headless --path game -s res://addons/gdUnit4/bin/GdUnitCmdTool.gd --ignoreHeadlessMode`.
  Without `--ignoreHeadlessMode` the runner never exits under `--headless`; a
  session that backgrounds it and waits for a notification hangs forever. Run
  it in the foreground with a timeout, never in the background.
  With no arguments it runs every tracked suite (`git ls-files`, minus the
  non-suite helpers `test_support.gd`, `paced_event.gd`, `node_loopback.gd`,
  `net_loopback.gd`, `link_support.gd`, `stalled_server.gd`,
  `contract_fixtures.gd`, `floor_fixtures.gd`, `source_sweep.gd`,
  `ledger_support.gd`, `effect_support.gd`, `refund_support.gd`, `momentum_support.gd` and `status_support.gd`) in that listed order, the same list and order in CI
  and locally, and exits 2 if that list is empty rather than passing on zero suites (#232). gdUnit4 stops a suite at its first failing case; add `-c`
  with `-a` selections to see every failing case in a suite.
  `scripts/game-tests.sh --reverse` runs the same suites in the opposite order and
  takes no other arguments — use it to reproduce an order-dependent leak
  between suites, which is what the viewport input-handled flag every
  `after_test()` asserts on (`TestSupport.assert_input_flag_clear`) guards
  against. If a full run reports fewer cases than the last green run of the
  same commit, compare per-suite counts before reading it as a test change;
  on this tree the count has been stable across fresh checkouts with and
  without the import (#167).
- Headless Godot runs get a per-worktree user data dir (#898). Godot puts
  `user://` at `$XDG_DATA_HOME/godot/app_userdata/isekai`, and gdUnit4's
  `user://tmp` there was shared by every worktree, so concurrent runs wiped
  each other's files. `game-tests.sh`, `gameplay-test.sh`, `loop-test.sh`,
  `soak-game-tests.sh` and `ci-local.sh`'s direct godot steps pass godot
  `env XDG_DATA_HOME=<dir>` from `scripts/lib/godot_user_dir.sh`: the
  worktree's `git rev-parse --git-path isekai-godot-data`, inside the git dir,
  never tracked, removed by `git worktree remove`. Override with
  `ISEKAI_GODOT_DATA_HOME=<dir>`; `ISEKAI_GODOT_DATA_HOME=~/.local/share`
  restores the shared dir. `demo.sh`, `repro-startup.sh` and the export
  scripts keep the real dir on purpose. Never export `XDG_DATA_HOME`
  script-wide: uv reads it too. Known limit: isolation is per worktree, not
  per invocation, so two concurrent runs inside one worktree still share it.
- Playtest capture (a scripted run, as frames) needs a display-backed renderer;
  never combine `--headless` with `--write-movie`. Godot 4.7.2's dummy renderer
  crashes in the movie writer with `texture_2d_get: Parameter "t" is null`,
  even for a minimal project. `--write-movie`'s path resolves against `--path`'s
  directory, not the shell's cwd — a relative path silently writes zero frames
  while Godot still logs a normal "Done recording movie" summary and exits 0
  (see `docs/playtests/2026-09-23-ceiling-recovery.md`). On a desktop display,
  use an absolute path:
  `godot --rendering-method gl_compatibility --path game res://tools/play/play_main.tscn --write-movie <absolute-dir>/f.png --fixed-fps 30 --quit-after 420`
  Confirm frames were written: `ls <absolute-dir>/f*.png | wc -l` must be
  non-zero — Godot's "Done recording" summary is not evidence frames were
  written.
  In displayless CI, wrap the same command with Xvfb:
  `xvfb-run -a godot --rendering-method gl_compatibility --path game res://tools/play/play_main.tscn --write-movie <absolute-dir>/f.png --fixed-fps 30 --quit-after 420`
  Confirm frames were written: `ls <absolute-dir>/f*.png | wc -l` must be
  non-zero — Godot's "Done recording" summary is not evidence frames were
  written.
- Oracle: `uv`, `ruff check`, `mypy --strict`, `pytest`. Postgres in a local
  docker container per the template's quickstart. Run every gate from the
  `oracle/` root (`uv run ruff format --check .`, `uv run ruff check .`), never
  scoped to `isekai_oracle/`: alembic writes migrations in its own quote
  style, and two tickets have failed CI on an unformatted migration that the
  package-scoped check never saw. `ruff format --check .` covers
  `alembic/versions/`; `ruff check .` deliberately skips it
  (`[tool.ruff.lint] exclude`). `alembic revision` formats the new file
  itself: a `[post_write_hooks]` entry in `oracle/alembic.ini` runs
  `ruff format` on it, so there is no manual step on the host. The hook
  needs ruff on the path the revision is generated from.
  `devspace run alembic:revision` has none (the image sets
  `UV_NO_DEV=1`): alembic writes the file, then fails with
  `Could not find module ruff`, so format that file by hand with
  `uv run ruff format <file>`. If ruff itself exits non-zero, alembic
  ignores it silently, so confirm with `uv run ruff format --check .`.
  `uv run alembic heads` must print one head.
- Contract lint/type gate: `uv tool run ruff check contract/scripts`,
  `uv tool run mypy --strict --config-file contract/pyproject.toml contract/scripts`.
- Local model: LM Studio, OpenAI-compatible, on the home LAN. The host is on
  DHCP and moves; confirm the address before a live run, never trust a
  hardcoded one.
