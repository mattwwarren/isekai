# isekai-viewer

Browser half of isekai (異世界): the skill tree a player earned, drawn live
(RFC 0001 C5). Generated from `react-template` via Copier — see
`.copier-answers.yml` — but a real, hand-edited app, not a template checkout.

Read the repo root [`CLAUDE.md`](../CLAUDE.md) and
[`ARCHITECTURE.md`](../ARCHITECTURE.md) before designing anything here.

## What this owns

- The skill DAG for one actor: nodes, lineage edges, proficiency, dormancy
- The live patch loop: three SSE event types applied to a local store
- The provenance panel: what motif, events and prompt earned a skill

## What this never does

- Never writes. Every route it touches is a `GET`; play happens in Godot.
- Never authenticates a user. The oracle's world routes carry no user or
  tenant identity (they are exempt from `AuthMiddleware` and
  `TenantIsolationMiddleware`), so the template's auth layer is gone rather
  than left wired to a provider that would never be configured.

## The oracle routes it reads

All three are world-scoped and stand behind the shared `X-Isekai-Token`
secret, which this app sends as a `token=` query parameter:

- `GET /worlds/{world}/actors/{actor}/skills` — the whole tree, once, at mount
- `GET /worlds/{world}/skills/{skill_id}/provenance` — one node's panel
- `GET /worlds/{world}/actors/{actor}/stream` — SSE, `grant` / `evolution` / `decay`

D-LINK originally reserved the template's Socket.IO server for browsers. C5
supersedes that: this traffic is one-way, so it rides server-sent events and
the oracle grows no Socket.IO server. The token is a query parameter because
`EventSource` cannot set a request header.

## Seed once, then patch

`TreeViewerPage` fetches the tree once and every later change arrives on the
stream and patches the store in place (`features/tree/store.ts`). Nothing
refetches on an event — that is the whole point of the stream, and a cache
invalidation would pull the entire tree back for one moved node.

## Types are hand-written against the contract

`src/api/types.ts` is written against `contract/schema/skill.json`, not
generated from the oracle's OpenAPI. The JSON Schema in `contract/` is what
both processes validate against (D-TEST); generating from one process's view
of it would make the viewer agree with the oracle rather than with the
contract. `Effect` is deliberately opaque — the viewer displays skills, it
never interprets an effect.

Mock data comes from `contract/fixtures/skill/valid/*.json` — the real golden
fixtures — for the same reason (`src/mocks/factories/actor.ts`).

## Gate commands

Run from `viewer/`:

```
npm run lint        # biome
npm run typecheck   # tsc --noEmit
npm run test -- --run
npm run build
```

## Layout

- `src/api/` — `skills.ts` (the three URLs, token handling), `types.ts` (contract types)
- `src/features/tree/` — store and reducer, layout walk, canvas, feed, provenance panel
- `src/mocks/` — MSW handlers over the contract fixtures (`npm run dev` uses them)
- `src/components/ui`, `src/components/shared` — shadcn/ui and template leftovers still in use
