# Muse-Glimmer removed from Strata (2026-12-28)

> **Historical.** The P100/GTX 1060 hardware era ended on 2026-12-30; current host is a
> single RTX 3060 12 GB (sm_86). Kept for reference only.

Status: **removed from the Strata stack on this PC**. Strata now serves only the two Qwen4
models (`swift-qwen4-35b-a3b-gsq-rco-iq3_xxs` and `qwen4-35b-a3b-gsq-rco-iq3_xxs`).

This note records why Muse-Glimmer was removed and what was left on disk so it can be revisited
later. Earlier investigation notes remain in:

- `strata-muse-glimmer-p100.md` — P100/sm_60 diagnosis and the GTX 1060 fallback attempt.
- `build_strata_glimmer_for_tesla_p100_sm_60.md` — how the local `sm_60` binary was built.

## Why it was removed

Muse-Glimmer 1.5 30B (GSQ-RCO IQ3_XXS) did run on the Tesla P100 via a locally built `sm_60`
`strata-glimmer` 0.1.94 binary, but it did not behave well enough with Strata on this machine:

- **Target-only speed was modest:** ~14.16 GiB VRAM at 144K context, ~75.7 pp/s prefill and
  ~14.0 tok/s decode on the P100, with no CPU-FFN split.
- **DFlash-2 was slower than target-only on Pascal (`sm_60`):**
  - `--ids 200000 --max-tokens 24 --ctx 4096 --temp 0` (greedy), target-only: **14.19 tok/s**
    (23 rounds).
  - DFlash W=16: **1.33 tok/s** (16 rounds; `avg_draft=119.6 ms`, `avg_target=956.4 ms`).
  - `--draft-k 4` (W=5): **3.26 tok/s** (`avg_target=320.8 ms`).
  - There is no TC16 on `sm_60`; batched verify tiles `T` in small chunks (3-token GEMV tiles,
    4-token DP4A tiles), so a T=16 verify costs ~13.5x a T=1 decode and cannot pay for itself.
- **Batched verify changed greedy output on near ties:** on the same prompt at position 8, T=1
  raw logits ranked `3399` (`71.584`) above `19164` (`71.249`), while T=5/T=16 row-0 logits
  (bit-identical to each other) ranked `19164` (`71.997`) above `3399` (`71.935`). This flipped
  the verified token (`...2019-2020年第二学期...` instead of `...2019-2020年高二...`). Across the
  prefix, T=16 vs T=1 logits differed by roughly 0.2-0.5 RMS (max ~1.5); this points at
  T=1 vs T>1 kernel dispatch numerics on `sm_60`, not DFlash acceptance logic or stale KV.
- **Direct P100 use required a custom build:** the bundled `strata-glimmer` 0.1.94 has no
  `sm_60` kernels (`sm_61`–`sm_120a` only). The local standalone `sm_60` build worked around
  that, but the resulting combination was still slow with DFlash and numerically divergent on
  near ties.

## What was removed from `~/dev/strata`

Removed from the tracked Strata layer (commit `5290fe5` had kept the model with DFlash off; the
follow-up removal commit removed it entirely):

- The third backend and all `GLIMMER_*` environment variables in `docker-compose.yml`.
- The `/home/nui/dev/strata-glimmer-sm60/out:/opt/custom-glimmer:ro` bind mount.
- Muse-Glimmer config generation and the third router backend/port (`8083`) in
  `gsq/entrypoint.sh`.
- Muse-Glimmer notes from `README.md` and `AGENT.md`.

Runtime cleanup in `Strata-data/` (not tracked in git):

- `install/strata-muse-glimmer-1.5-30b-gsq-rco-iq3_xxs.json`
- `install/strata-muse-glimmer-1.5-30b-gsq-rco-iq3_xxs.log`
- `Strata-data/packs/glimmer-muse-glimmer-1.5-30b-gsq-rco-iq3_xxs/` (exported tokenizer only)

## Left on disk (not removed)

- Target model: `~/llmaCPP/models/Muse-Glimmer-1.5-30B-GSQ-RCO-IQ3_XXS.gguf`
- Drafter: `~/llmaCPP/models/dflash-Muse-Glimmer-1.5-30B-Q4_K.gguf`
- Local `sm_60` binary: `~/dev/strata-glimmer-sm60/out/strata-glimmer`
- Build recipe/source extraction: `~/dev/strata-glimmer-sm60/src` (pinned source commit
  `20026432573c`, `engine/src/glimmer`)

## Re-testing later

Only re-add Muse-Glimmer to Strata if a later `sm_60` build makes batched verify both fast and
numerically equivalent to T=1, or if upstream adds proper `sm_60` support. The direct test used:

```bash
docker run --rm --gpus '"device=0"' \
  -v /home/nui/llmaCPP/models:/models:ro \
  -v /home/nui/dev/strata-glimmer-sm60/out:/custom:ro \
  --entrypoint sh strata:0.2.44-qwen4-pascal-gsqmtp -c '
    LIB_DIR=/opt/strata/components/shapes/glimmer/engine/0.1.94-linux-x86_64-cuda-cuda12
    export LD_LIBRARY_PATH=/custom:$LIB_DIR
    /custom/strata-glimmer --model /models/Muse-Glimmer-1.5-30B-GSQ-RCO-IQ3_XXS.gguf \
      --ctx 4096 --parallel 1 --kv auto --cpu-ffn auto --suffix 0 --profile \
      --ids 200000 --max-tokens 24 --temp 0'
```

Add `--draft /models/dflash-Muse-Glimmer-1.5-30B-Q4_K.gguf` to compare DFlash against
target-only.
