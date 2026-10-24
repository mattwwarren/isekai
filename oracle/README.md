# isekai-oracle

FastAPI backend for isekai (異世界). Owns motif detection, skill invention,
validation, balance, floors, personas, and persistence — never on the game's
frame hot path.

Generated from [fastapi-template](https://github.com/mattwwarren/fastapi-template)
via Copier; see `.copier-answers.yml` for the generation parameters. Unlike a
plain template checkout, this directory is a real, hand-editable service —
edit it directly.

See the repo root [`CLAUDE.md`](../CLAUDE.md) and
[RFC 0001](../docs/rfcs/0001-skill-engine-and-sandbox.md) for the contract
this service implements.

## Development

Do not `pre-commit install` here; the repo uses worktrees and the hook would
land in the shared `.git`. Run `uv run pre-commit run --all-files` manually
before pushing; the merge gate (root `CLAUDE.md`) does not run pre-commit.

Auth is disabled (`auth_enabled=false`, `AuthMiddleware`/`TenantIsolationMiddleware`
commented out in `main.py`), so `GET /organizations` and `GET /memberships`
401 for every caller until the auth-enablement follow-up lands.

## Template Variables

See [fastapi-template's `copier.yaml`](https://github.com/mattwwarren/fastapi-template)
for the full set of options this service was generated with.
