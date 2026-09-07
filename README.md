# 異世界 — isekai

A top-down soulsborne descent where your skills are invented from how you play.

Dodge a lot and the game notices, names what you are doing, and makes it a
skill with effects it balanced against everyone else. Talk your way through a
floor and a charisma tree grows the same way. Death makes you choose what to
forget. NPCs learn from watching you and teach it back. Kill one and the
dungeon replaces them in the time it takes a model to think.

There are thirteen verbs and no skill points. The model never invents a verb —
a verb is animation plus simulation code — it invents skills and their effects,
inside a grammar the oracle validates and balances before anything is granted.
Social verbs are combat verbs, so the game is beatable without a strike.

## The controls

- **WASD** — move
- **Shift** — sprint (drains stamina while held)
- **Space** — jump
- **Ctrl** — dodge (i-frames, so it is a read on the tell, not an escape)
- **C** — crouch
- **Alt** — sneak
- **E** — observe
- **Left mouse** — strike
- **Right mouse** — block; released tight against an incoming blow, it parries
- **Q** (or middle mouse), held — the social radial; aim with WASD and release
  to fire persuade, intimidate, deceive or soothe
- **Tab** — warp menu

## Run the demo

Needs `docker`, `uv`, `npm`, and Godot 4.7.2 on your `PATH` (or `GODOT=` set to
it), plus LM Studio reachable on your LAN serving an OpenAI-compatible endpoint.

```
scripts/demo.sh http://<lm-studio-host>:1234/v1
```

The base URL is required and has no default: that host is on DHCP and moves, so
a hardcoded address would be a wrong answer that looks like a working one.

It starts Postgres, the oracle in live mode against your model, the game as a
listen server you can play, and the tree viewer at
`http://localhost:5174/worlds/world-1/actors/player:1`.

Then play: roll through a square's swings and answer each one with a strike, a
dozen times or so. The oracle notices "dodge, then strike" as a pattern, asks
the model for a skill that comes out of it, checks the answer against the
Effect grammar and the balance band, and grants it. It shows up in the viewer
with the name and flavour line the model wrote, and the node's panel shows the
events that earned it.

A friend on your network joins the same run with:

```
godot --path game -- --connect=<your machine's address>
```

## Run the loop test

The same loop with no model in it — a scripted bot plays, recorded fixtures
stand in for the model, and the run fails unless the play earned a skill:

```
scripts/loop-test.sh
```

This is what CI runs (`.github/workflows/ci.yml`, the `loop` job). No test in
this repo ever reaches a live model.

## Where things live

- `contract/` — the JSON Schema and golden fixtures both processes validate
  against. Drift between the two sides is a CI failure, not a mystery.
- `oracle/` — Python service: motif detection, invention, validation, balance,
  floors, personas, persistence. Never on the frame hot path.
- `game/` — Godot 4.7 project: the real-time simulation, server-authoritative
  from the first commit.
- `viewer/` — the browser skill-tree viewer.
- `docs/rfcs/` — the design. Start with
  [RFC 0001](docs/rfcs/0001-skill-engine-and-sandbox.md); its
  `## Resolved decisions` are the contract.
- [ARCHITECTURE.md](ARCHITECTURE.md) — every one of those decisions restated as
  a one-paragraph principle, which is the faster read.
