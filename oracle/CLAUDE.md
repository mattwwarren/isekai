# isekai-oracle

Python half of isekai (異世界): Godot simulates, the oracle thinks (D-SPLIT).
Generated from fastapi-template via Copier — see `.copier-answers.yml` for
generation parameters, but this is a real, hand-edited service, not a
template checkout.

Read the repo root [`CLAUDE.md`](../CLAUDE.md) and
[`ARCHITECTURE.md`](../ARCHITECTURE.md) before designing anything here; every
`D-*` id below traces to [RFC 0001](../docs/rfcs/0001-skill-engine-and-sandbox.md).

## What this owns

- Motif detection (`motifs/` — compiler, engine, evaluators, tracker) — D-MOTIF
- Usage credit and proficiency (`domain/credit.py` pure math, `services/credit_service.py`) — D-CREDIT
- Validation (`contract/validate.py`, `skills/validator.py`) — D-GEN
- Power budget and clamps (`skills/budget.py`, `skills/clamps.py`) — D-BUDGET
- Balance simulation (`balance/` — stats, policies, fight, check) — D-SIM. The
  player stat block and telegraph table are a deliberate copy of
  `game/resources/*.gd`; D-SPLIT keeps the runtimes independent, so retuning
  either side means retuning both.
- Invention — RFC-scoped (A5/A6), not yet implemented; `floors/persona_source.py`
  ships only `RecordedPersonaSource` today, no live model client exists in
  this tree yet
- Floors (`floors/` — layout, roster, rumors, service, document) — D-FLOOR
- Personas (`floors/personas.py`, `floors/persona_source.py`) — D-NPC
- Persistence (`models/`, `db/`, `alembic/`)

## What this never does

- Never runs on the frame hot path (D-SPLIT) — Godot owns real-time state.
- Never talks to Godot over the network except the one raw WebSocket added in
  C1 of RFC 0001; the template's existing Socket.IO server stays as-is, for
  the browser tree viewer only (D-LINK).

## Module map

- `api/` — FastAPI routers (admin, documents, floors, health, memberships, organizations, ping, users)
- `balance/` — stat-level Monte Carlo: stats, policies, fight, check — D-SIM
- `contract/` — mirrors the root `contract/` JSON Schema (common, effect, event, floor, motif, skill, validate)
- `core/` — template-derived infra: config, auth, permissions, tenants, logging, metrics, middleware, pagination, storage
- `db/` — base, session, retry
- `domain/` — pure-function domain math with no I/O (`credit.py`) — D-CREDIT
- `floors/` — floor generation, personas, rumors, depth curves — D-FLOOR, D-NPC
- `models/` — SQLModel tables
- `motifs/` — compiler, conditions, engine, evaluators, loader, tracker — D-MOTIF
- `services/` — membership, motif tracker, organization, user, credit services
- `skills/` — budget, clamps, validator — D-BUDGET, D-GEN
- `tests/` — conftest.py + unit/, integration/, fixtures/, helpers/, mocks/

## Gate commands

Run from `oracle/`:

```
uv run ruff check
uv run ruff format --check
uv run mypy --strict isekai_oracle
uv run pytest
```

`pytest` spins up a real Postgres via the docker-compose harness at
`tests/docker-compose.yml` through `pytest-docker` — not SQLite, not mocks —
and enforces a 90% coverage gate (`--cov-fail-under=90` in `pyproject.toml`).

## D-LLM: recorded models only

Live mode targets LM Studio's OpenAI-compatible endpoint with qwen3.8-27b
pinned. No test is ever allowed to hit a live model — tests run only against
recorded prompt-response fixtures. Every live call is logged together with
the event window that caused it, as provenance.

## Settings

Configuration is `pydantic_settings.BaseSettings` reading `.env`
(`core/config.py`). Key vars: `DATABASE_URL`, `ISEKAI_WORLD_ID` (single world
per instance in v0.1.0), `LOG_LEVEL`. Copy `dotenv.example` to `.env`.

## Migrations

Alembic lives at `oracle/alembic/`, run via `uv run alembic upgrade head`.
Never use `create_all`/`drop_all`.

## Local dev note

Do not `pre-commit install` here — the repo uses worktrees and the hook
would land in the shared `.git`. Run `uv run pre-commit run --all-files`
manually, or rely on CI.
