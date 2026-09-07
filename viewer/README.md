# isekai-viewer

The browser half of isekai (異世界): one player's skill tree, drawn as a DAG and
updated live as they play. RFC 0001 C5.

Every skill on screen was invented by a model from how that player actually
plays — this is where you can watch it happen.

## Run it

```bash
npm install
npm run dev          # http://localhost:5174
```

Then open `/worlds/<world>/actors/<actor>` — for example
`/worlds/isekai/actors/player:fixture`.

With no oracle running, MSW serves the golden contract fixtures from
`contract/fixtures/skill/valid/`, so the tree renders offline.

To point at a real oracle, set `VITE_API_URL` (and `VITE_ISEKAI_TOKEN`, if that
oracle has `ORACLE_TOKEN` set) in `.env.development.local`.

## What it shows

- **The DAG** — a node per granted skill, edged by lineage. Proficiency is a
  bar; a dormant skill is greyed.
- **Recent** — grants and evolutions as they arrive.
- **Provenance** — for a selected skill: the motif that earned it, the events
  behind it, and the prompt hash. Model calls stay empty until C2 (#19)
  persists them.

## How it stays current

The tree is fetched once at mount, and three server-sent event types patch it
in place afterwards: `grant`, `evolution`, `decay`. Nothing refetches.

## Checks

```bash
npm run lint
npm run typecheck
npm run test -- --run
npm run build
```
