# Contract

JSON Schema and golden fixtures for Event, Motif, Effect, Skill, Floor — the
one source of truth both `oracle/` and `game/` validate against.

Clamp ranges (per-target `mul`/`add`/`set` bounds on verb, resource, attribute,
and compositional effect parameters) are enforced by the oracle's
`skills.clamps`/`skills.validator` layer at validation time, not by the JSON
Schema or Pydantic contract models — a schema-valid document can still be
clamp-illegal.
