# Contract

JSON Schema and golden fixtures for Event, Motif, Effect, Skill, Floor — the
one source of truth both `oracle/` and `game/` validate against.

Clamp ranges (per-target `mul`/`add` bounds on verb, resource, attribute, and
compositional effect parameters) are enforced by the oracle's
`skills.clamps`/`skills.validator` layer at validation time — `set` is
forbidden outright for every target path, not range-limited — not by the JSON
Schema or Pydantic contract models. A schema-valid document can still be
clamp-illegal.
