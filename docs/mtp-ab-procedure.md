# MTP Weight Swap + A/B Benchmark Procedure (Qwen4-35B-A3B GSQ-RCO IQ3_XXS)

Covers swapping shard 1 (`Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf`) between old and new MTP weights, re-prepping Strata's MTP draft pack, and running the hotrod-style A/B benchmark against both `llama-server` and `Strata`. Everything here is reversible — old weights and packs are never deleted.

## Why a separate procedure

Shard 1 carries the MTP drafter head (`nextn.*` tensors). Swapping it changes MTP acceptance rate and decode tok/s without changing the model's main weights. Shard 2 (the PLE table) and the `gsq-iq3/` symlinks are **never touched**. Shard 1 is ~15.5 GB, so use `mv` (same-filesystem rename, zero extra disk) — **no symlinks**, because relative symlinks escape the `/models` mount inside containers and absolute host paths don't resolve either.

## Files created

| Path | Purpose |
|---|---|
| `benchmark_results/mtp-ab/bench_ab.py` | hotrod-style harness: PREFILL short/long, DECODE 128/256/512, temp 0, 2 warmup + 5 measured runs, median + MTP acceptance |
| `benchmark_results/mtp-ab/old-llama-server.json` | baseline, old MTP weights, llama-server |
| `benchmark_results/mtp-ab/new-llama-server.json` | new MTP weights, llama-server |
| `benchmark_results/mtp-ab/new-strata.json` | new MTP weights, Strata |
| `docs/mtp-ab-procedure.md` | this file |

## Phase 0 — Harness

`bench_ab.py` already exists at `benchmark_results/mtp-ab/bench_ab.py`. Usage:

```bash
python3 benchmark_results/mtp-ab/bench_ab.py \
    --base http://127.0.0.1:8080 \
    --model Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.gguf \
    --tag old-llama-server \
    --runs 5 --warm 2
```

For Strata add `--key <api-key>` and point `--base` at `:8090`. The key is readable via `docker exec strata cat /data/state/api-key`.

Cases: PREFILL short (~270 tok), PREFILL long (~5.7k tok), DECODE prose 256, DECODE list 512. Metrics: tok/s (prompt + predicted), MTP acceptance (`draft_ok / draft_n`), wall time, NaN/error check.

## Phase 1 — Baseline, old weights, llama-server

```bash
curl -s -X POST http://127.0.0.1:8080/models/load \
    -H 'Content-Type: application/json' \
    -d '{"model":"Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.gguf"}'
# wait until /v1/models reports status=running
python3 benchmark_results/mtp-ab/bench_ab.py --base http://127.0.0.1:8080 \
    --model Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.gguf --tag old-llama-server
curl -s -X POST http://127.0.0.1:8080/models/unload \
    -H 'Content-Type: application/json' \
    -d '{"model":"Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.gguf"}'
```

## Phase 3 — Weight swap (reversible, ~1 min)

**Status: already completed.** New shard1 (Dec 12, improved MTP drafter) is now the active model in `models/`. Old shard1 (Dec 7) archived to `models/old-mtp-weights/`.

Same filesystem, real `mv`, no symlinks. To perform or reverse the swap:

```bash
cd /home/nui/llmaCPP/models
# Forward: promote new shard1 (already done):
#   mv old-mtp-weights/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf \
#       Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
# Rollback: restore old shard1:
mv Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf old-mtp-weights/
mv old-mtp-weights/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf \
    Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
```

Verify inside the container before loading:

```bash
docker exec llm-server test -r /models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf
curl -s -X POST http://127.0.0.1:8080/models/unload ...   # if currently loaded
curl -s -X POST http://127.0.0.1:8080/models/load ...      # watch for NaN / load errors
```

Rollback: `mv old-mtp-weights/...` back over the main path, delete the new copy.

## Phase 4 — Benchmark, new weights, llama-server

Same command as Phase 1 with `--tag new-llama-server`. Compare:
- decode tok/s (±3% = noise)
- MTP acceptance rate (the north-star metric; must not be ~0)
- prefill tok/s

## Phase 5 (optional) — Strata side

Strata and llama-server share the single RTX 3060 12 GB and cannot both hold a model, so **unload llama-server first** and free host RAM (Strata's guard wants 18 GB MiB available + 11,000 MiB free VRAM; after a Qwen4 load and expert cache, ~11.1 GiB of the 12 GB is used).

### Strata re-prep — important finding

The GSQ shard's MTP drafter tensors are `nextn.*` in **Q4_K** format. `tools/mtp_rt.py` expects `mtp.layers.*` tensors in Q2_0/Q8_0 and will fail with `KeyError`. Use **`tools/mtp_qwen4_rt.py`** instead, which reads `nextn.*` and dequantizes Q4_K → f32 → Q8_0 native blob:

```bash
docker exec strata /opt/strata/terminal/python/bin/python3 \
    /opt/strata/terminal/tools/mtp_qwen4_rt.py \
    --gguf /models/gsq-iq3/Qwen4-35B-A3B-UD-IQ3_XXS-00001-of-00002.gguf \
    --out /data/Strata-data/models/qwen4-35b-a3b/prepared/UD-IQ3_XXS/mtp-rt
```

**Never delete the old pack** — rename it instead:

```bash
# inside the strata container (root-owned files, use docker exec):
mv .../mtp-rt .../mtp-rt-old        # back up old pack
mv .../mtp-rt-new .../mtp-rt        # activate new pack
# rollback: reverse the two moves
```

Then `docker compose up -d strata` (lazy start; first request loads ~2–4 min, mlocks ~10.7 GB PLE in RAM). Keep requests flowing so the 900 s idle-unload doesn't trip mid-bench. Run the same `bench_ab.py` against `:8090` with `--key`.

### Strata RAM guard

`STRATA_MIN_FREE_RAM_MIB: "18000"` in `~/dev/strata/docker-compose.yml` is a safety guard. **Do not disable it** unless you have confirmed free RAM; Strata mlocks ~10.7 GB PLE + ~11 GB expert arena and will OOM the host if there isn't headroom. If a load stalls at "expert arena needs 11.28 GiB of RAM", stop Strata, free RAM, restore the guard, and retry.

## Rollback (full)

1. Swap shard 1 back: `mv old-mtp-weights/<file> models/<file>` (old is already at main path if you never swapped forward; if you did, reverse).
2. Swap Strata pack back: `mv mtp-rt mtp-rt-new; mv mtp-rt-old mtp-rt`.
3. Restart both containers if either is holding the old model in memory: `docker compose restart llama-server strata`.
4. Nothing is deleted — old file, old pack, and old bench results all remain.

## Known non-issues

- No hashing/verification of model files at load; llm-mobile lists presets by name (unaffected by the swap).
- Models are git-ignored; `compose-backup/` is untouched by this procedure.
- Shard 2 and `gsq-iq3/` symlinks are untouched throughout.
