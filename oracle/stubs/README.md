# Vendored SQLAlchemy stubs

`pyproject.toml` sets `mypy_path = "stubs"`, so `sqlalchemy/__init__.pyi` and
`sqlalchemy/ext/asyncio/__init__.pyi` shadow the real SQLAlchemy types and give
`select()` / `AsyncSession.execute()` `Any` returns. This shadow is load-bearing:
removing it drops those calls back to SQLAlchemy 2.0's strict generics, which
SQLModel's `Field(sa_column=...)` pattern does not type-check cleanly against —
a live probe raised the oracle `mypy --strict` error count from 34 to 165
(`call-overload` on `select(Membership.role)`, `arg-type` on `.where(bool)`, and
similar). Do not "clean up" these stubs without first re-solving that
SQLModel/SQLAlchemy interaction.
