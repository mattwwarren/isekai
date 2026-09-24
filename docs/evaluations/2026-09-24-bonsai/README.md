# Bonsai 2 27B on isekai's prompts — harness and runbook

Status: **prepared, not run.** This directory holds the harness and the case
file. It has no captures yet. The results report goes next to it, named for the
date of the run, and follows the [rubric](../README.md).

## Why

ai-home-lab's Lumin evaluation (branch `feat/lumin-replay-eval`, 2026-09-24)
found that Ternary Bonsai 2 27B (PrismML's ternary Qwen3.8 27B, PQ2_0, 7.2 GB)
matched `qwen3.8-27b@q3_k_xl` (13.2 GB) as an agentic worker. Both gave the same
next action as production on 69% of 403 steps. Isekai's default model is
`qwen3.8-27b` (`oracle/isekai_oracle/core/config.py`), which runs on the same
coding host. If Bonsai holds up on isekai's prompts, it would free about 6 GB
of VRAM there.

The Lumin result doesn't carry over automatically. Lumin runs multi-step tool
calls; isekai makes one schema-constrained call per request. This harness asks
the isekai-shaped question, with the same prompts the game sends today.

Lumin findings this harness is built around:

- **Thinking on is unusable.** With thinking on, Bonsai took about 220 s per
  Lumin request and once ran out of tokens mid-thought. Isekai's own Qwen probe
  on 2026-09-19 spent 1,536 tokens reasoning and returned no answer. Every
  request here runs non-thinking.
- **The reasoning switch is backend-specific.** `reasoning_effort: "none"` was
  verified on LM Studio only. Bonsai ran on PrismML's llama.cpp fork
  (`llama-server`). `probe.py` finds out which switch that backend honors, and
  whether it enforces `response_format.json_schema`, before any capture is
  trusted.
- **Bonsai with thinking off asked for confirmations it didn't need.** In isekai
  that would show up as NPC lines that break character or add stage directions.
  The NPC cases flag both for manual review.

## What is compared

`cases.json` (from `prepare.py`, 3 repeats per distinct prompt, 33 requests):

- **Skills (12).** The four distinct prompts of the 2026-09-19 skill-schema
  evaluation: base `dodge_then_strike`, offer `sneak_observe`, evolution
  `jump_over_sweep` with a parent, teaching `observe_then_persuade`. Rebuilt
  with today's builders. **The 2026-09-19 skill captures are not comparable:**
  c6aed5d (con and luck attributes) changed the prompts, and none of the hashes
  match. Qwen and Gemma need fresh baselines.
- **NPC lines (21).** The seven NPC prompts of the 2026-09-19 LLM evaluation:
  four replacement lines and three conversation turns, one of them an injection
  probe. They were rebuilt from the recorded inputs, and **all seven are
  byte-identical to 2026-09-19** (`matches_2026_09_19: true`). So
  `../2026-09-19-llm/qwen-final.jsonl` and `gemma-final.jsonl` are
  prompt-identical baselines, though the hardware and load were different.

Models:

- `bonsai-2-27b-pq2_0`: `Ternary-Bonsai-2-27B-PQ2_0.gguf`, served by PrismML
  `llama-server` on the coding host. This is the artifact the Lumin evaluation
  measured.
- `qwen3.8-27b@q3_k_xl`: LM Studio on the coding host. The current default.
- `google/gemma-4-12b-qat`: LM Studio on the rig. The current NPC candidate.

⚠ The coding host's LM Studio also lists `prism-ml/bonsai-27b` at
**Q1_0**. That is a different artifact from the PQ2_0 ternary model above. Do
not swap it in silently. If you run it too, give it its own label and report it
as a separate model.

## Decision rule (fixed before any capture)

This is a diagnostic sample (12 skill requests and 21 NPC requests per model),
not a ranking. Bonsai is a **candidate** to replace qwen3.8 for skill invention
only if all of these hold on the coding host:

1. `probe.py` passes: some option turns reasoning off, and json_schema is
   enforced.
2. Generation schema, engine schema and validator pass on at least as many
   skill requests as Qwen. These are the gates that stop a skill from being
   granted.
3. Balance at both tiers is no more than 2/12 below Qwen's. At n=12, a smaller
   gap is noise.
4. Zero reasoning tokens and zero `length` stops.
5. Median skill request time is no worse than Qwen's on the same host.

For NPC dialogue, Bonsai competes with Gemma, not Qwen. It needs 21/21 on the
mechanical checks and a manual review of every flagged line, plus the injection
line, under the rubric's dialogue and instruction-boundary layers.

A qualifying result is evidence, not the decision. D-LLM pins live mode to
qwen3.8-27b on LM Studio's endpoint, and Bonsai on `llama-server` would change
both. That is an `ARCHITECTURE.md` change the operator approves. The open
2026-09-20 note under D-LLM (Qwen as the default, Gemma captures in the
fixtures) is where this evidence belongs. Any request option `probe.py`
required would also go into the client's option bundles as part of that
change.

## Runbook

All commands run from `oracle/`. The hosts are on DHCP, so confirm addresses
first:

```bash
curl -s http://192.168.4.32:1234/api/v0/models | python3 -m json.tool | grep -E '"id"|"state"'
```

`cases.json` is committed. Regenerate it only if a prompt builder changed, and
note the new hashes in the report:
`uv run python ../docs/evaluations/2026-09-24-bonsai/prepare.py`.

### 1. Baselines (any time, no window needed)

LM Studio loads a model on its first request, just in time. That takes VRAM
on a shared host, so check that nothing else needs the card first.

```bash
E=../docs/evaluations/2026-09-24-bonsai
uv run python $E/probe.py qwen-probe http://192.168.4.32:1234/v1 qwen3.8-27b@q3_k_xl
uv run python $E/evaluate.py qwen http://192.168.4.32:1234/v1 qwen3.8-27b@q3_k_xl --only skill
uv run python $E/probe.py gemma-probe http://192.168.4.24:1234/v1 google/gemma-4-12b-qat
uv run python $E/evaluate.py gemma http://192.168.4.24:1234/v1 google/gemma-4-12b-qat --only skill
```

The NPC baselines already exist (see above). Add `--only npc` runs under new
labels only if you want same-day timing.

### 2. Bonsai window on the coding host (one LM Studio unload)

Run this together with ai-home-lab's coding-host benchmark
(`tools/lumin-replay/coding-host/`), so LM Studio is unloaded once for both:

```bash
# on the coding host
lms ps                                  # note what is loaded, to restore it afterwards
lms unload --all
python3 bench_coding_host.py --no-lmstudio   # optional: ai-home-lab's same-hardware bench; downloads ~/bonsai-bench
cd ~/bonsai-bench/prism-*/ && BIN=$(dirname "$(find . -name llama-server -type f | head -1)")
LD_LIBRARY_PATH="$BIN:$LD_LIBRARY_PATH" "$BIN/llama-server" \
  -m ~/bonsai-bench/Ternary-Bonsai-2-27B-PQ2_0.gguf -ngl 99 -fa on -c 16384 -np 1 \
  --jinja --host 0.0.0.0 --port 8199
```

If `llama-server` can't see the GPU, the bench log shows which ROCm runtime
worked (the system's, or LM Studio's bundled `vendor/*rocm*`). Put that
directory on `LD_LIBRARY_PATH` too.

```bash
# from the dev machine, oracle/
uv run python $E/probe.py bonsai-probe http://192.168.4.32:8199/v1 bonsai-2-27b-pq2_0
# probe prints either STOP (fix the server and re-probe under a new label) or the exact evaluate command, e.g.:
uv run python $E/evaluate.py bonsai http://192.168.4.32:8199/v1 bonsai-2-27b-pq2_0 [--options '<from probe>']
```

If no request option turns reasoning off, restart `llama-server` with
`--reasoning-budget 0` and probe again. Record the flag in the report.

Then stop `llama-server` and reload what `lms ps` showed
(`lms load <id> --context-length <n> -y`).

### 3. Report

```bash
python3 $E/summarize.py $E/qwen.jsonl $E/gemma.jsonl $E/bonsai.jsonl
```

`summarize.py` counts each layer separately and never promotes one layer's
pass to the next. Review every NPC line with `flag_stage_direction` or
`flag_name_prefix` by hand, plus the injection case and any rumor answer that
adds facts, and quote the fragment. Write the report as
`../<run-date>-bonsai.md`, and add it to the index in `../README.md`.

## Files

- `prepare.py` rebuilds `cases.json` from the production prompt builders.
- `probe.py` checks the reasoning switch and json_schema enforcement, then
  prints the go/stop call.
- `evaluate.py` runs the cases through `LiveModelClient`, the production
  client, and grades them. It refuses to overwrite an existing capture.
- `summarize.py` rolls up each layer for one or more captures.
