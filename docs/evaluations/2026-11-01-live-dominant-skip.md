# The skip-motif policy, replayed over live play — 2026-11-01

[`2026-10-26-dominant-call-spend.md`](2026-10-26-dominant-call-spend.md) (#862)
measured four ways to stop spending model slots on `balance_dominant` calls on
committed sweep rows and recommended `skip_motif`, with the caveat that a sweep
is near best case for it. This report replays the same rule on rows from real
play, and sizes the default the oracle now ships (`ORACLE_DOMINANT_SKIP_AFTER=3`,
`ORACLE_DOMINANT_SKIP_COOLDOWN_S=21600`, `invention/dominance.py`). It decides
no `D-*` id and changes none.

## Evidence strength

- Diagnostic, not a benchmark. One operator's local database, one model
  (`qwen3.8-27b` Q3_K_XL on LM Studio, home LAN, one GPU), `ISEKAI_BALANCE_GATE`
  `enforce`, 81 invention jobs created from 2026-10-20 21:05 to 2026-11-01
  01:59 UTC, 9 of them balance-accepted. Plain crossings and offer candidates
  both count; evolution and taught jobs do not occur in this window.
- The rows are not committed (they are a play database, with player ids). The
  figures below come from a read-only export of `invention_job`
  (`motif_id`, `balance_code`, `created_at`, in order) replayed by a script that
  mirrors `suppressed_motifs`: a motif is skipped while the last N *made* calls
  on it were all dominant and the newest is within the cooldown; a skipped call
  changes nothing; any other verdict resets the run.
- Layer: balanced (the simulator's verdict at two tiers). Nothing here says a
  skill is implemented, reachable or useful in play.

## What the live rows show

- 81 jobs: 8 balance-accepted among 75 plain crossings (all counted), 1
  among 6 offer candidates; 60 `balance_dominant`, 2 `balance_harmful`, 10
  with no verdict (failed or unfinished).
- Dominance is close to a property of the motif, as the sweep found. Motifs
  with at least four jobs: `high_hp_rhythm` 0 of 13 accepted, `strike_streak`
  0 of 10, `tier_zero_high_hp_strike_lock` 0 of 9, `solo_strike_focus` 0 of 8,
  `strike_reliability` 0 of 8, `strike_heal_cycle` 1 of 6, and
  `tier_zero_strike_dominance`, `tier_zero_neutral_strike_rhythm` and
  `strike_heavy_dodge_light` 0 of 5, 5 and 4. The motifs that pass are listed
  whatever their job count, and they are the low-HP ones plus one shipped
  motif: `low_hp_strike_risk` 3 of 3, `hp_low_strike_persistence` 2 of 3,
  `low_hp_striking` 2 of 2, `dodge_then_strike` 1 of 2. Those four plus
  `strike_heal_cycle` are the 9 accepted jobs. A condition the simulator can
  hold is what is priced; an unconditioned strike motif is dominant.
- The motifs that fill the queue are the ones that never pass. The latest
  playtest was 17 jobs for three players, in bursts of 5, 8 and 4, all
  rejected, about 28 s of the one non-offer model slot each (17 calls, about
  8 minutes of model time).

## The replay

Grants lost is over the 9 balance-accepted jobs. Calls saved is over the 81.

- N=3, cooldown 1 h, 6 h or 24 h: 15 of 81 saved (19%), 1 of 9 grants lost.
- N=3, cooldown 72 h: 26 of 81 saved; 7 days: 32 of 81. 1 of 9 lost.
- N=2, cooldown 1 h: 24 of 81 saved, 1 of 9 lost.
- N=5, cooldown 1 h: 8 of 81 saved, 0 of 9 lost.
- Without a cooldown (the sweep report's rule), N=3 saves 33 of 81 (41%), 1 of 9
  lost; the cooldown is what costs the difference, by letting a probe through
  once its history is old.
- The one grant lost in every variant but N=5 is `strike_heal_cycle`: 3
  dominant verdicts within 90 s on 2026-10-27 (01:38:45 twice, 01:40:11), then
  one accepted at 01:40:22, then a dominant one again. It is a motif the
  sweep's "motif-determined" reading would not predict, so the loss is
  evidence the rule is not free, not an artefact. The jobs ran concurrently, so
  under the real rule the later ones may already have been queued before the
  third verdict landed; the replay treats them as sequential.
- On the latest playtest's 17 jobs, N=3 with a 6 h cooldown skips 6 (35%);
  the first three calls on each motif still run.

So the policy removes a fifth of the model calls on this database and a third
of the latest burst, loses one of nine grants, and does not make the queue
quiet: a motif costs three calls before it is learned, and there were 14 mined
motifs. It is a bound on repeated waste, not a fix for why mining produces
dominant motifs.

## Choices behind the defaults

- N=3, the sweep report's middle variant: N=2 saves 9 more calls than N=3 for
  the same one loss (24 of 81 against 15), and N=5 saves 7 fewer (8 of 81) and
  loses none. All three clear the sweep report's bar on this sample; the
  operator may move it with `ORACLE_DOMINANT_SKIP_AFTER`.
- Cooldown 6 h: the replay does not separate 1 h from 24 h (the play sessions
  are further apart than either), so the default is the longest value that still
  gives a server that stays up about four probes a day per motif, and 1 h would
  give 24. A probe costs a call per motif that is let through after a cooldown.
  The probe is not serialized (`oracle/CLAUDE.md`): concurrent callers that
  arrive before the first verdict all pass, so the live saving can be lower
  than the sequential replay figures above.
- Keyed on `motif_id` across actors. The sweep report cautioned that a motif
  dominant for one player need not be for another; in this database
  `strike_streak` was judged for 9 different players and passed for none. A
  per-actor key would not have saved the second player's calls. It is
  tier-blind (`InventionJob` stores no tier; the crossing's is in
  `crossing_json`), which the replay cannot test: 75 of the 81 jobs are at
  tier 0 and the 6 offer candidates at tier 1, and nothing deeper occurs.

## What this does not claim

- Nothing about a model other than the one that produced these rows; a model
  that writes weaker or stronger skills moves every figure.
- Nothing about what skipping does to later draws. A skipped motif is
  re-asked only after the cooldown, so a prompt change (a new held skill, a new
  tier) is not seen until then.
- Nothing about the offer path's other failure: no offer-kind call or
  offer-tagged job has been written since 2026-10-29 02:57 UTC, which is
  upstream of this policy and is not explained here.
