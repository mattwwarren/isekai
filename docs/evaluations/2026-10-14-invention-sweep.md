# Invention sweep report

re-judged from a recorded capture; 2 motifs, 13 calls, diagnostic sample.

**Diagnostic sample.** Fewer than 30 calls: every rate below is a diagnostic reading with a wide interval, not a representative benchmark and not a model ranking.

This sample reflects the #495 completion-budget harness (2026-10-05) conditions, not the production prompt or cap (768).

## Input

- rows: 13; motifs: dodge_then_strike, sneak_observe
- label: #495 completion-budget harness (2026-10-05)
- request max_tokens: 512 12, 1024 1
- production max_tokens: 768
- phases: capture 12, rerun-1024 1
- rows carrying a harness-only widening: 6
- duplicate case names: B-2 x2 (capture, rerun-1024)

## Evidence

- sources: harness 13
- client kinds: not recorded 13
- models (exact id): qwen3.8-27b@q3_k_xl 13
- temperatures: 0.7 13
- balance verdict source: simulated_now 9, not recorded 4
- received but not judged: 0
- re-judge skipped: no reply text 4
- sampling variance is the model's, unseeded; temperature is recorded per row

## Capture checklist

Each row in the rows file carries: prompt hash, exact model id, endpoint (`<lm-studio-host>`), request options, schema (`skill_draft`; its version is the prompt hash, D-SCHEMA), response or error, finish reason, usage, wall-clock duration and the per-layer verdicts. The prompt text is not recorded; a value a row lacks is printed `not recorded`.

## Transport

- calls: 13; transport completed: 13; reply received: 9; timed out: 0
- no reply: 4 (no usable reply 4, transport failure 0)
- finish reasons (n 13, unrecorded 0): stop 9, length 4
- tokens over 13 calls (unrecorded 0): prompt 32879, completion 5424
- tokens/s (unrecorded 0): n 13, min 10.64, median 13.21, max 14.27

## Generation schema

- overall: 9/9 evaluated, rate 1 (95% CI 0.7009-1); 9/13 of all calls
- dodge_then_strike: 6/6 evaluated, rate 1 (95% CI 0.6097-1); 6/7 of all calls
- sneak_observe: 3/3 evaluated, rate 1 (95% CI 0.4385-1); 3/6 of all calls
- no usable reply (outside evaluated): 4
- LiveModelClient refuses a draft that violates the requested schema in-client (ModelOutputError), so a live schema violation is a no_usable_reply call outside this layer's evaluated count; of_all_calls is the rate over every call.

## Engine contract

- overall: 9/9 evaluated, rate 1 (95% CI 0.7009-1); 9/13 of all calls
- dodge_then_strike: 6/6 evaluated, rate 1 (95% CI 0.6097-1); 6/7 of all calls
- sneak_observe: 3/3 evaluated, rate 1 (95% CI 0.4385-1); 3/6 of all calls
- parse failed: 0
- engine power total over accepted rows: n 9, min 0.1867, median 0.8018, max 1.995
- engine_power_total is the post-scaling total, bounded by compute_budget(tier, lineage_depth) (engine_budget on each row): a reply that overspent was scaled down, so overshoot shows only in the share scaled below 1.0.
- scaled below 1.0: 1 of 9 accepted (share 0.1111, min 0.6055)
- rejected by code: none

## Simulation (balance)

- overall: 5/9 evaluated, rate 0.5556 (95% CI 0.2667-0.8112); 5/13 of all calls
- dodge_then_strike: 2/6 evaluated, rate 0.3333 (95% CI 0.09677-0.7); 2/7 of all calls
- sneak_observe: 3/3 evaluated, rate 1 (95% CI 0.4385-1); 3/6 of all calls
- balance_dominant (harsher-tier verdict): 4/9 evaluated, rate 0.4444 (95% CI 0.1888-0.7333); 4/13 of all calls
- balance_harmful (harsher-tier verdict): 0/9 evaluated, rate 0 (95% CI 0-0.2991); 0/13 of all calls
- accepted with a delta of exactly 0.0 at every tier (inert): 5
- balance delta (harsher tier): n 9, min 0, median 0, max 0.454
- earned tier codes: balance_dominant 4, balance_accepted 5
- deeper tier codes: balance_dominant 3, balance_accepted 6
- verdict basis: simulated_now

## Effect forms

- effects by form: simple 25, chain 4, aura 3
- rows using each form: simple 9, chain 4, aura 3
- effects on balance-evaluated rows: 32; interpreted 10 (condition ignored on 7), form ignored 7, not interpreted 15
- Balance interprets only a simple effect on a stat the simulator models, unconditionally: when and duration are ignored, and chain, convert and aura effects are never interpreted.

## Latency

- overall: n 13, p50 35.88, p90 38.02, p95 40.64, max 40.64 s
- dodge_then_strike: n 7, p50 26.02, p90 40.64, p95 40.64, max 40.64 s
- sneak_observe: n 6, p50 36.05, p90 38.02, p95 38.02, max 38.02 s
- Nearest-rank percentiles over the seconds of transport_completed calls; p95 equals max when n < 20.

## Offer batches

Offer mode is reproduced rather than driven: each batch is the offer path's candidate count of distinct motifs, chosen by a seeded hash ranking rather than the motif tracker, judged at the minimum balance tier and admitted through two offer-priority model slots. Tracker selection, the collection deadline's retire and demote rules and the link are not exercised; the deadline is only compared against.

- no offer rows in this input

## Play export

- no play export in this input

## What this does not claim

- Nothing here shows a skill is implemented, reachable in play, or useful in play: those layers are not measured.
- No dialogue quality and no injection safety claim: neither is checked mechanically here.
- A small sample is a diagnostic reading, not a ranking of models or prompts.
- Balance is the stat-level simulator's verdict at the tiers balance_tiers names for the crossing (the earned tier and one deeper, capped at the maximum difficulty tier, so a teaching skill at the cap is judged at a single tier 3). It ignores when and duration and never interprets chain, convert or aura effects.
- Production offer prompts carry the player's per-actor attribute profile and their existing skills; the sweep uses the untrained default profile plus --existing K golden fixture skills.
- A sweep makes one attempt per call with no retry, so no_usable_reply, exhaustion and deadline_hit are a lower bound on play, not a copy of it.
