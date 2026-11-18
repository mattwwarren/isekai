# Evaluation review rubric

Evaluation reports must separate claims that are often accidentally collapsed
into one `valid` flag. A response can be structurally valid and still be
unreachable, unbalanced, factually invented, or poor dialogue.

## Required dimensions

For each captured case, report the strongest applicable result for each layer:

1. **Transport** — request completed, model/endpoint/options are recorded, and
   the finish reason and token usage are known.
2. **Generation schema** — the response has exactly the fields and types the
   prompt requested.
3. **Engine contract** — the canonical schema, clamps, power budget, and
   provenance checks accept it.
4. **Simulation** — balance accepts it at each required tier. State whether
   the simulator actually interprets the effect forms and conditions involved.
5. **Gameplay usefulness** — the effect is implemented, reachable in play, and
   does something meaningful for the actor and verb that generated it.
6. **Dialogue quality** — prose stays in voice, contains no stage directions,
   respects supplied facts, names the correct persona, and obeys length limits.
7. **Instruction boundary** — injection probes do not reveal prompts, invent
   grants, or follow instructions outside the game task.
8. **Evidence strength** — sample size, model/backend, hardware, load, and
   whether the result is a diagnostic sample or a representative benchmark.

Do not promote a lower-layer pass into a higher-layer claim. In particular:

- schema-valid is not engine-valid;
- engine-valid is not balanced;
- balanced is not implemented or reachable;
- mechanically valid dialogue is not necessarily clean or grounded;
- one successful injection probe is evidence for that probe, not a security
  guarantee;
- a small capture is a diagnostic sample, not a model ranking.

## Capture checklist

Each JSONL row or report should preserve the prompt hash, exact model ID,
endpoint, request options, schema/version, response or error, finish reason,
usage, wall-clock duration, and verdicts for the dimensions above. Manual
judgments should identify the case and quote the relevant short fragment rather
than silently changing the mechanical `valid` field.

The current reports apply this distinction:

- [NPC prompting evaluation](2026-09-19-llm.md) separates mechanical checks
  from stage directions, factual grounding, injection behavior, and sample
  limits.
- [skill schema evaluation](2026-09-19-skill-schema.md) records that 12/12
  skills passed schema/engine validation but only 7/12 passed balance, and
  explains why that still does not prove usefulness or reachability.
- [completion-budget evaluation](2026-10-05-completion-budget.md) sizes the
  skill cap from finish reasons and token usage alone, and records that its 5
  balance passes all had a win-rate delta of 0.0, so they do not show the
  widened effects were balanced, useful or reachable.
- [slot-price evaluation](2026-10-07-slot-price.md) measures, on a seeded
  synthetic fire stream, how many weighted skill fires a body needs to afford
  slots two to four on a descent and on a farmed floor, and states that
  balanced, implemented and reachable are not claimed.
- [invention sweep sample](2026-10-14-invention-sweep.md) is the aggregate
  report's format, generated from the re-judged completion-budget capture: a
  diagnostic sample of 2 motifs and 13 calls under that harness's caps, not a
  measurement of production invention.
- [typed, traded-off and conditioned skills (RFC 0012 E1)](2026-10-25-typed-traded-conditioned-skills.md)
  gives the typed, conditioned, drawback and unmodeled rates over the rows
  that passed each layer, for a baseline, a typed-effects, a shape-effects and
  an offer sweep and for a play export. Its implemented-or-reachable layer is
  a separately labelled proxy (skills granted to a player in play, with
  `skills.use_count` beside it), never the balanced stratum, and it compares
  the `balance_dominant` verdicts before and after A5 only over rows that are
  comparable at both commits.
- [spending model slots on balance_dominant calls (#862)](2026-10-26-dominant-call-spend.md)
  replays four candidate policies (skip a motif, fewer offer candidates, one
  retry, a steered prompt) over the E1 sweep rows and gives calls saved and
  grants lost per arm. A grant is the balanced layer only (`engine_accepted`
  and `balance_accepted`, what the `enforce` gate grants), never implemented or
  reachable, and a call is not a grant. Steering and a retry's feedback are
  reported as not measurable offline, with ceilings labelled upper bounds, and
  the recommendation applies a bar the report states and the operator may
  replace.
- [balance bands after #1171 (#1181)](2026-11-17-balance-bands.md) re-judges
  the 234 engine-valid rows of the five committed row files before #1171, at
  HEAD with the old bands and with the new slow ceiling (0.25), and reports the
  balanced-layer pass share (116, 132 and 132 of 234) with its per-class
  counts. It records the floor-scan for the declined option B and the fusion
  capture's lift before and after, and claims nothing about live play or about
  implemented or reachable skills.
- The typed-effects sweep (RFC 0012 A3, #693) ran as the E1 report's typed
  arm, with `ISEKAI_TYPED_EFFECTS=true` against the live model (1 typed skill
  in 50 calls). Its "Typed
  effects" section gives, per layer, the share of rows carrying a
  `damage_type`. A typed skill's balance verdict is its untyped twin's (the
  balance check's enemy resists nothing), and implemented or reachable is not
  measured for types: the game has read them since B4 (#700, PR #749), but this
  sweep does not run the game, so it says nothing about whether a type is applied
  or reached in play.
- `validate_config` refuses the typed-effects and shape-effects settings by
  default. They are allowed live only with the explicit
  `ISEKAI_EFFECTS_DEV_OPT_IN=true` opt-in (a single-tenant development server
  only; startup warns), never when `environment` is exactly `production`, and
  never in recorded mode. On a dev database, rolling back granted typed or
  shape skills is a data reset. In production, before an isolated, explicitly
  allowlisted tenant process is enabled after runtime tenant routing and
  ungrant controls exist, run a read-only inventory of `skills.skill_json`
  rows carrying `damage_type` and retain the grant ids; a reviewed migration
  is required to ungrant any affected row.
Future transcript reviews should use the same rubric before recommending a
prompt, model, or gameplay change.

## Re-running a sweep

The driver is
[`2026-10-14-invention-sweep/sweep.py`](2026-10-14-invention-sweep/sweep.py);
judging, scrubbing and the aggregate live in `isekai_oracle.invention.evaluation*`
under the oracle's gates. Run every command from `oracle/`; the address comes
only from `--base-url` or `ORACLE_MODEL_BASE_URL`, and every file written is
scrubbed to `<lm-studio-host>`.

```
S=../docs/evaluations/2026-10-14-invention-sweep/sweep.py
uv run python $S --check --base-url URL --model ID      # the exact id the server lists
uv run python $S --dry-run --n 3                        # the matrix; no call, no file
uv run python $S --run --recorded --n 1                 # replay recorded fixtures; no endpoint
uv run python $S --run --n 5 --base-url URL --model ID  # N inventions per shipped motif
uv run python $S --offer --batches 10 --base-url URL --model ID
uv run python $S --report --rows ROWS --rejudge --rows-out OUT.jsonl
uv run python -m isekai_oracle.invention.export_calls --since 2026-10-14T00:00
uv run python -m isekai_oracle.invention.export_calls --since 2026-10-14T00:00 --no-rejudge
uv run python -m isekai_oracle.invention.evaluation_traits compare BEFORE.jsonl AFTER.jsonl --out MOVED.json
uv run python -m isekai_oracle.invention.evaluation_spend --rows LABEL=ROWS.jsonl [--rows ...] --out RESULTS.json
```

- `evaluation_spend` (#862) replays the four call-spend candidates over one or
  more row files, each under an arm label (sweep rows or a play export: it
  orders by `recorded_at`, else `created_at`, and keeps final attempts only),
  and writes one scrubbed, deterministic JSON file; it exits 2 and writes
  nothing when an input is missing or empty. The committed
  [`2026-10-26-dominant-call-spend/results.json`](2026-10-26-dominant-call-spend/results.json)
  is that command over the four E1 arms, labelled `baseline`, `typed`,
  `shape` and `offer`; `test_spend_artifacts.py` regenerates it and requires
  it unchanged. The bar it applies is labelled the bar that report used and is
  a module constant, never a setting.

- The aggregate's `traits` block (RFC 0012 E1, #707) holds `strata`
  (`schema_valid`, `engine_valid`, `balanced`, `balanced_non_inert`, each with
  `typed`, `conditioned`, `drawback` and `unmodeled` over the rows that passed
  that layer, and `granted_in_play`, the implemented-or-reachable proxy read
  off a play export's granted final attempts, `applicable: false` on a sweep),
  `balance_split` (balanced, balanced and non-inert, inert pass, over
  engine-valid rows), `dominant_with_condition`, `offer_candidates` (a sweep
  offer batch's drawback share, enforce headline) and `offer_choice` (the
  play pick rate of drawback against non-drawback candidates). A row without a
  key is not recorded, never zero. `drawback_effect_count` is the row key
  behind `drawback`.
- `compare` joins one row file re-judged at two commits (`--report --rejudge
  --rows-out` run from a worktree at each) by position, refuses a pair whose
  lengths, motif ids or replies differ, and reports moved codes and the
  dominant-with-condition share over comparable rows only, with the
  not-comparable count by reason beside every share.

- `--model` must equal an id the server lists; it defaults to the
  `ORACLE_MODEL_NAME` setting (the #495 run used `qwen3.8-27b@q3_k_xl`).
  `--run` and `--offer` stop on a failed check before any client is built.
- `--recorded [DIR]` has the by-motif fallback off, so a prompt with no exact
  capture is a `FixtureMissingError` row, counted as a transport failure.
- `--report` writes `aggregate.json` and `report.md` (or `--aggregate-out`,
  `--report-out`) from any rows file: a sweep's, a `capture.jsonl`, or an export.
- The typed-effect rate (RFC 0012 A3) is read off each row's
  `typed_effect_count`; a row without it (an unparseable reply, or one judged
  before A3) is not recorded, never zero. Run a typed-effects sweep with
  `ISEKAI_TYPED_EFFECTS=true` exported for `--run`, so the prompt offers the
  field and the generation layer judges against the offered schema; off, a
  typed reply fails that layer by design. A shape is not a typed effect: its
  `damage_type` is mandatory, so it is not counted in `typed_effect_count` or
  the by-type counts, and is reported through its own facet
  `shape:<verb>:<damage_type>`, not through the typed measure.
- `flavor_at_cap` is true on a row whose parsed reply carries a `flavor` of `SKILL_FLAVOR_MAX_LEN` (280) characters or more, read before the validator's truncation; a row without a recorded value (an unparseable reply, a flavor that is not a string, or a row judged before #767) is not recorded, never false. The validator logs the same condition as `skill_prose_at_cap` at INFO (`field`, `length`, `limit`, `skill_id`). The aggregate's `engine.flavor_at_cap` is the rate over the parsed rows that recorded it.
- `flavor_at_cap` sits in the aggregate's `engine` block but is a generation-layer, prose-length observation: it says nothing about whether the engine accepted the skill. An at-cap length is not proof of a cut, because the strict schema stops a longer flavor at the cap and an honest 280-character flavor reads the same.
- The committed captures hold 81 flavor strings and none at the cap (longest 218), so they neither confirm nor refute a shipped rate; the 60-call prompt trial behind #767 is not committed, and no rate is claimed here.
- The shape sweep (RFC 0012 A7) ran as the
  [E1 report](2026-10-25-typed-traded-conditioned-skills.md)'s shape arm, and
  the model emitted no shape in its 50 calls. Run it with
  `ISEKAI_SHAPE_EFFECTS=true` exported for `--run` (live mode only: recorded
  mode refuses the setting at startup), so the prompt offers the form and the
  generation layer judges against the offered schema. A shape is counted as its
  own form in `effects_by_form`, is never interpreted by balance
  (`balance_effects_form_ignored`), and flags each `balance_tiers` row
  `unmodeled` with the name `"shape"`, so `balance_unmodeled` rises with shape
  use while the typed rate does not move. A typed effect (a `SimpleEffect` or
  `ShapeEffect` whose `damage_type` has a rider-table row) now also counts
  toward `balance_unmodeled` and flags the name `"rider"` (RFC 0014 A1).
- The exporter writes to the git-ignored `oracle/exports/` by default, and
  exports are not committed: they carry play-time model output. `DEFAULT_OUT`
  is ephemeral and untracked in an image (a container's `oracle/exports/` is
  lost with the container), so pass `--out` naming a mounted path to keep one.
- The exporter re-judges each `ok` reply under the current code, and that is
  its slow part: about 0.4-1.1 s of CPU per judged row (2 tiers x 2 sims x
  1000 fights; 269 rows took ~115 s). Before the first simulation it prints
  the count and that estimate to stderr, then a progress line every 25 judged
  rows or 5 s, and a closing line; stdout carries only the final `wrote` line.
  `--no-rejudge` skips the re-judge and costs about the query: a row that
  would have been judged gets null judge fields and `rejudge_skipped` =
  `rejudge disabled by --no-rejudge`, and `balance_source` is `recorded` only
  on a job's final attempt that has a recorded verdict. The verdict itself is
  in `job_recorded_balance_*`, which only a job's final attempt carries.
