# MTP speculative-decoding sweep on the P100 — llama-server vs Strata — 2026-12-27

> **Historical.** The Tesla P100 was retired on 2026-12-30; the host now has a single
> RTX 3060 12 GB (sm_86) running Betelgeuse. Kept for reference only.

Goal: find the best MTP draft depth (`n-max`) and acceptance gate (`p-min`) for the
Qwen4-35B-A3B GSQ-RCO IQ3_XXS model ("Swift") on the P100, comparing the two
inference stacks that share the card:

- **Primary llama-server** (`llm-server`, :8080) — `llama-server:kmic-dec-05`
  (Kmic-68 P100 fork) and `llama-server:ggml-dec26` (upstream ggml), Swift preset
  in `models/models.ini`, MTP sidecar from the model's `nextn.*` head.
- **Strata** (:8090, container `strata`) — `strata:0.2.44-qwen4-pascal-gsqmtp`
  (q4_lite engine 0.1.94), model `swift-qwen4-35b-a3b-gsq-rco-iq3_xxs` (and the
  second model `qwen4-35b-a3b-gsq-rco-iq3_xxs` behind the lazy router).

## Harness — fixed workload, comparable across stacks

Same script shape on both endpoints:
`POST /v1/chat/completions`, `temperature: 0`, `max_tokens: 512`, non-streaming,
JSON mode with the same messages:

- `system`: coding-agent prompt listing tools
  `read_file/edit_file/search/run_tests`, asking for JSON tool calls.
- `user`: debug two bugs in the failing `orders-svc` discount test suite, emit a
  detailed multi-step tool-call transcript (≥400 words, ≥6 tool-call JSONs).
- Prompt length ~449 tokens (Strata reports `prompt_n: 449`).

Measurement: `timings.predicted_per_second` from the response (decode tok/s only),
plus `timings.draft_n` / `timings.draft_n_accepted` for acceptance. 3 runs per
config in the first pass; the tie-breaker used **1 discarded warmup + 5 measured
runs** per config. Every parameter change was followed by a full container
recreate (`docker compose up -d --force-recreate <service>`), never a reload.

Notes:

- Primary llama-server runs were **bit-identical** across repeats (same draft
  counts each run) because the greedy target/drafts are deterministic there.
- Strata runs varied run-to-run (±2–4 tok/s, different outputs even at temp 0
  because the engine's draft/accept path has sampling in it — `spec-min-p` is
  precisely that sampling gate). Its first request after load is cold
  (`cache_n: 0`); later requests reuse the 445-token cached prompt (`prompt_n: 4`).
  That is why the tie-breaker discards a warmup and why the first sweep's
  3-run medians were noisy.
- Swift and the original Qwen4 are different models; Strata's `MTP_SPEC` is
  global, so both must be checked before changing it.

Raw results: `/tmp/opencode/nmax_results/*.json` (llama-server),
`/tmp/opencode/strata_results/*.json` (Strata). Scripts:
`/tmp/opencode/nmax_bench.py`, `/tmp/opencode/strata_nmax_bench.py`,
`/tmp/opencode/strata_tiebreak.py`, `/tmp/opencode/set_strata.py`.

## 1. Primary llama-server — n-max sweep (p-min 0.0)

| Build | `spec-draft-n-max` | Decode tok/s | Draft | Accepted | Accept % |
|---|---:|---:|---:|---:|---:|
| kmic-dec-05 | **2** | **51.96** | 493 | 264 | 53.5 |
| kmic-dec-05 | 3 | 48.29 | 648 | 295 | 45.5 |
| kmic-dec-05 | 4 | 39.79 | 872 | 293 | 33.6 |
| ggml-dec26 | **2** | **37.47** | 497 | 262 | 52.7 |
| ggml-dec26 | 3 | 35.87 | 643 | 295 | 45.9 |
| ggml-dec26 | 4 | 35.85 | 708 | 333 | 47.0 |

Clear win for **n-max 2** on both builds; kmic is ~39 % faster than ggml on this
workload. Draft acceptance falls as depth rises (more speculative slots accepted
per step but more rejected lookaheads).

## 2. Primary llama-server — p-min sweep (kmic-dec-05, n-max 2)

| `spec-draft-p-min` | Decode tok/s | Draft | Accepted | Accept % |
|---:|---:|---:|---:|---:|
| **0.0** | **51.96** | 493 | 264 | 53.5 |
| 0.60 | 41.43 | 317 | 229 | 72.2 |
| 0.65 | 42.40 | 317 | 241 | 76.0 |
| 0.70 | 40.55 | 294 | 234 | 79.6 |
| 0.75 | 37.30 | 246 | 196 | 79.7 |

On llama-server the gate is **harmful** here: higher p-min raises acceptance but
cuts draft attempts enough to lose speed. Keep **p-min = 0.0**.

## 3. Strata — how the knobs map

Strata builds its run config at container start from `gsq/entrypoint.sh`:

- `MTP_SPEC` env → `qwen4_mtp_spec` in `/data/install/strata-qwen4-…-gsq-iq3.json`
  → engine `--spec N` (default 3 in `~/dev/strata/docker-compose.yml`).
- `qwen4_mtp_min_p` config key → engine `--spec-min-p` (there is no compose env
  for it by default; when the key is absent the engine default is **0.5**).
  During this sweep a temporary `MTP_MIN_P` env → `qwen4_mtp_min_p` writer was
  added to `gsq/entrypoint.sh` and later reverted; to change p-min permanently
  either add that key in the entrypoint writer or add a stable env hook, since
  the entrypoint regenerates the JSON on every `docker compose up`.
- Acceptance counters are in `timings.draft_n` and `timings.draft_n_accepted`;
  Strata accepts `ignore_eos` via `max_tokens` length runs as well (`finish_reason: length`).

## 4. Strata — n-max sweep (p-min default 0.5), first pass (3 runs, no warmup)

| `MTP_SPEC` | Decode tok/s (median) | Runs | Accept % (range) |
|---:|---:|---|---:|
| 2 | 74.20 | 70.7 / 74.2 / 75.2 | 85–87 |
| 3 | 73.80 | 72.7 / 73.9 / 73.8 | 76–80 |
| **4** | **74.70** | 69.9 / 74.7 / 76.7 | 67–77 |
| 5 | 71.30 | 71.3 / 74.8 / 69.2 | 63–70 |

This first pass *looked* like a small n-max 4 win (~0.5–0.9 tok/s), within noise.

## 5. Strata — p-min sweep at n-max 4

| `--spec-min-p` | Decode tok/s (median) | Accept % |
|---:|---:|---:|
| 0.0 | 68.90 | 51–55 |
| 0.25 | 71.50 | 50–65 |
| **0.5** (default) | **74.70** (same as §4 nmax4) | 64–74 |
| 0.6 | 70.60 | 73–78 |
| 0.65 | 68.10 | 72–81 |
| 0.7 | 68.90 | 76–84 |
| 0.75 | 70.00 | ~75–82 |

On Strata the **default p-min = 0.5 is best**. 0.0 lets too many weak drafts
through (and issues far more draft tokens: 579–605 vs 390–461 at 0.5); higher
values raise acceptance but starve draft attempts. Note this is the opposite
conclusion from llama-server (§2), where p-min 0.0 won — likely different
draft/sampling implementations.

## 6. Tie-breaker — 1 warmup discarded + 5 measured runs

Because the first pass's n-max 4 "win" was ~1 % and Strata is noisy, both models
were re-measured at n-max 2 / 3 / 4:

| Model | `MTP_SPEC` | Decode tok/s (median) | Runs | Draft med | Acc med | Accept % |
|---|---:|---:|---|---:|---:|---:|
| Swift | 2 | 71.20 | 71.9 / 71.2 / 70.1 / 70.1 / 71.4 | 239 | 215 | 90.0 |
| Swift | **3** | **76.80** | 77.1 / 76.8 / 76.5 / 76.8 / 76.8 | 348 | 287 | 82.5 |
| Swift | 4 | 68.50 | 72.5 / 70.0 / 67.7 / 68.1 / 68.5 | 416 | 274 | 65.9 |
| Original | 2 | 70.30 | 67.7 / 69.9 / 70.3 / 70.3 / 70.3 | 251 | 212 | 84.5 |
| Original | **3** | **74.30** | 77.1 / 73.2 / 71.5 / 77.8 / 74.3 | 349 | 277 | 79.4 |
| Original | 4 | 75.50 | 75.5 / 75.9 / 71.1 / 75.4 / 76.6 | 425 | 312 | 73.4 |

**Verdict: keep `MTP_SPEC: "3"`.** The first sweep's n-max 4 advantage was noise;
with warmup + 5 runs, Swift at 4 falls to 68.5 tok/s (-8.3 vs 3) and original is
essentially tied (75.5 vs 74.3, with wider spread). n-max 2 is clearly slower on
Swift (71.2) and original (70.3). n-max 3 is the robust setting for both models.

Final settings left in place:

- **Strata**: `~/dev/strata/docker-compose.yml` `MTP_SPEC: "3"`, engine default
  `--spec-min-p 0.5`, image `strata:0.2.44-qwen4-pascal-gsqmtp` — unchanged from
  the committed state (compose and `gsq/entrypoint.sh` restored from
  `/tmp/opencode/strata-backups/` and recreated healthy).
- **Primary llama-server**: `models/models.ini` Swift preset
  `spec-draft-n-max = 2`, `spec-draft-p-min = 0.0`, image
  `llama-server:kmic-dec-05` — unchanged from committed state.

## 7. Headline comparison

Same P100, same Swift model, same 512-token agentic chat:

- Strata (q4_lite): **~76.8 tok/s** decode (n-max 3, p-min 0.5), prefill ~450 tok/s.
- llama-server kmic-dec-05: **~52.0 tok/s** decode (n-max 2, p-min 0.0).
- llama-server ggml-dec26: ~37.5 tok/s decode (n-max 2, p-min 0.0).

Strata's q4_lite engine is ~48 % faster than the Kmic llama-server build on this
workload, with higher acceptance at n-max 3 (82.5 %) than kmic at n-max 2 (53.5 %).

## 8. Playbook for the next MTP tuning session

1. **Back up before editing**: copy `~/dev/strata/docker-compose.yml` and
   `gsq/entrypoint.sh` (Strata regenerates the run config on every start);
   for llmaCPP follow AGENTS.md (`compose-backup/`, edit only `models/models.ini`
   for draft flags).
2. **Free the P100 first**: Strata and llama-server cannot both hold Swift
   (~15.5 GiB VRAM, plus RAM guard ≥18000 MiB free and VRAM ≥15000 MiB before
   Strata load). Confirm both containers are healthy and models unloaded with the
   `/health` endpoints on :8080 and :8090 before a sweep.
3. **Change one parameter, recreate the container**:
   - Strata: edit `MTP_SPEC` (and, if enabled, `MTP_MIN_P`) in
     `~/dev/strata/docker-compose.yml`; then
     `cd ~/dev/strata && docker compose up -d --force-recreate strata`;
     wait for HTTP 200 on `:8090/health`; verify the generated JSON at
     `Strata-data/install/strata-qwen4-35b-a3b-gsq-iq3.json` and the engine
     `--spec`/`--spec-min-p` in `Strata-data/install/strata-qwen4-35b-a3b-gsq-iq3.log`.
   - llama-server: edit the Swift block in `models/models.ini`,
     `docker compose up -d --force-recreate llama-server`, then load Swift via
     the llm-mobile UI/API.
4. **Measure properly**:
   - Fixed chat, `temperature: 0`, `max_tokens: 512` (Strata honours length
     runs), 3 runs minimum for llama-server (deterministic); for Strata use
     **1 discarded warmup + 5 measured runs** because outputs vary run-to-run
     and the prompt cache makes run 0 cold.
   - Compare medians, and check the draft/accept counters — a "gain" smaller
     than the run spread or accompanied by a collapse in acceptance is noise.
   - If a knob is global (Strata `MTP_SPEC` affects both models), test both
     models before adopting.
5. **Avoid these traps**:
   - Don't trust 3-run Strata medians: n-max 4 looked best by 0.9 tok/s and then
     lost by 8.3 tok/s in the tie-breaker.
   - llama-server and Strata disagree on p-min (0.0 vs 0.5 respectively): tune
     each stack separately, don't copy settings between them.
   - On llama-server, higher p-min raises acceptance but lowers throughput;
     on Strata, too-low p-min floods weak drafts and cuts throughput.
   - Use real file copies/backups, not symlinks, under the `/models` mount.
6. **Restore the committed config at the end** and verify health + unloaded
   state, even if the conclusion is "no change".
