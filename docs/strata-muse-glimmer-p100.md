# Strata + Muse-Glimmer 1.5 on Tesla P100 (`sm_60`) — blocker notes (2026-12-27)

> **Historical.** The P100 and GTX 1060 were retired on 2026-12-30; the host now has a
> single RTX 3060 12 GB (sm_86). Kept for reference only.

Status: **blocked on P100 hardware** with the shipped Strata glimmer engine; **works on the GTX 1060 (sm_61)** with a CPU-FFN fallback.
This file records the investigation so a future agent can retry hooking Muse-Glimmer to Strata on the P100 (sm_60) without redoing the diagnosis.

---

## Bottom line

- The bundled `strata-glimmer` **0.1.94** CUDA engine (in Strata image `strata:0.2.44-qwen4-pascal-gsqmtp`) ships **no `sm_60` kernel image**. Its ELF/fatbin arches are `sm_61,70,75,80,86,89,90,120a` (component manifest arches `61;70;75;80;86;89;90;120a`).
- On the P100 it loads the model, prints `READY 4096 stop`, then fails at the first GEMV:
  `FAIL glimmer_gemv_q8_1 failed for qtype=16 K=6656 N=4096 T=1`
  (`glimmer_gemv_q8_1` returns `cudaGetLastError() == cudaSuccess`, so the "kernel" silently never runs).
- A direct CUDA_CLI test proved it works on the GTX 1060 (sm_61) with `--cpu-ffn auto`:
  - `CUDA_VISIBLE_DEVICES=1`, no draft, `--ctx 2048 --kv q4_1 --cpu-ffn auto`: 33 CPU-FFN layers, 4578.9 MiB RAM, 4.95 GiB device bytes, ~1.82 tok/s.
  - With the local Q4_K DFlash drafter (`dflash-Muse-Glimmer-1.5-30B-Q4_K.gguf`): 45 CPU-FFN layers, 6165.8 MiB RAM, 5.02 GiB device bytes, only ~0.30 tok/s (draft verify is much slower with CPU FFN). Draft is therefore left **off** by default.
- The two Qwen4 models (`swift-qwen4-35b-a3b-gsq-rco-iq3_xxs`, `qwen4-35b-a3b-gsq-rco-iq3_xxs`) still run on the P100 and are unaffected.

---

## Current working setup (3rd model via GTX 1060)

Repo: `~/dev/strata` (uncommitted modifications in `docker-compose.yml`, `gsq/entrypoint.sh`, `gsq/preload-check.sh`, `gsq/router.py`).

- Strata router (`gsq/router.py`) runs three lazy Strata backends on loopback `127.0.0.1:8081` (Swift Qwen4), `:8082` (original Qwen4), `:8083` (Muse-Glimmer), published on host `:8090`.
- llmMobile reads `/models` from Strata (`services/model_svc.py::list_strata_models`), so no llmMobile code change was needed; all 3 IDs appear in the selector.
- Glimmer run config written by `gsq/entrypoint.sh` to `/data/install/strata-muse-glimmer-1.5-30b-gsq-rco-iq3_xxs.json`:
  - model: `/models/Muse-Glimmer-1.5-30B-GSQ-RCO-IQ3_XXS.gguf`
  - tokenizer: `/data/Strata-data/packs/glimmer-muse-glimmer-1.5-30b-gsq-rco-iq3_xxs/tokenizer` (exported with `strata-glimmer --export-tokenizer`; files `vocab.json`, `merges.txt`, `tokenizer.json`, `chat_template.jinja`, `token_type.json`)
  - args: `--model <gguf> --ctx 147456 --parallel 1 --kv auto --cpu-ffn auto` (no `--draft` by default)
  - `arch: "muse-glimmer"`, `family: "glimmer"`, `reasoning_effort: "xhigh"`, sampling `{temperature: 1.0, top_p: 0.95, top_k: 64}`, `gpu: 1`, text-only (`vision` false, no `--mmproj`).
- Compose env (`docker-compose.yml` under `strata` service):
  `GLIMMER_GPU: "1"`, `GLIMMER_CPU_FFN: "auto"`, `GLIMMER_KV: "auto"`, `GLIMMER_DRAFT: ""`, `GLIMMER_CONTEXT: "147456"`.
- Load guard: `gsq/preload-check.sh` was parameterized with `STRATA_PREFLIGHT_GPU` and `STRATA_MIN_FREE_VRAM_MIB`; the glimmer config sets `min_free_vram_mib: 5000` and runs the guard with `STRATA_PREFLIGHT_GPU=1`.
- Note: model load is quick (~4s), KV spills to host RAM (`kv_global=q4_1`, `host_mib=585` at 147k ctx, `kv_swa=fp16`), GPU usage is ~4.96 GiB, host RAM ~4.58 GiB. It blocks `llama-server-mini` on the 1060 while loaded.

### Test results on the 1060 workaround (via `:8090` router and `:8000` llmMobile proxy)

- `GET :8090/models` / `/v1/models` and `POST /v1/load {"model":"muse-glimmer-1.5-30b-gsq-rco-iq3_xxs"}` → loaded in ~3.7s, context 147456, concurrency 1.
- Chat through `:8090/v1/chat/completions`: works, ~5.1 pp/s prefill, ~1.9 tok/s decode.
- Chat through llmMobile `:8000/api/chat-strata/completions`: works, routed correctly.
- Switching to Swift Qwen4 (P100) works (~18s load, 86 tok/s decode); switching back to glimmer works (~8.6s); unload returns both GPUs/RAM to idle.

---

## Why the P100 fails — exact evidence

Container engine path:
`/opt/strata/components/shapes/glimmer/engine/0.1.94-linux-x86_64-cuda-cuda12/strata-glimmer`
(inside `strata:0.2.44-qwen4-pascal-gsqmtp`; component manifest lists CUDA arches `61;70;75;80;86;89;90;120a`).

Direct P100 test (GPU 0):

```sh
docker run --rm --gpus '"device=0"' \
  -v /home/nui/llmaCPP/models:/models:ro \
  --entrypoint sh strata:0.2.44-qwen4-pascal-gsqmtp -c '
    EXE=/opt/strata/components/shapes/glimmer/engine/0.1.94-linux-x86_64-cuda-cuda12/strata-glimmer
    export LD_LIBRARY_PATH=$(dirname $EXE)
    $EXE --model /models/Muse-Glimmer-1.5-30B-GSQ-RCO-IQ3_XXS.gguf \
         --ctx 4096 --parallel 1 --kv auto --cpu-ffn auto \
         --ids 200000 --max-tokens 4 --temp 1.0'
```

Output ends with `READY 4096 stop` then
`FAIL glimmer_gemv_q8_1 failed for qtype=16 K=6656 N=4096 T=1`.

Same command with `--gpus '"device=1"'` (GTX 1060, sm_61) succeeds and prints
`[glimmer] ready: arch=pascal ... draft=0 ... cpu_ffn=33/2500` and generates tokens.

---

## How to revisit / attempt a real sm_60 fix on P100

1. **Check for a newer prebuilt `strata-glimmer` engine/Strata image.** The shipped engine is `0.1.94`. Look for a release that adds sm_60 to the glimmer CUDA arch list/manifest. (Current upstream `~/dev/strata/Strata` `origin/main` at commit `464a7bde8` is v0.2.44/v0.1.96; its default arch sets also omit sm_60: `70;75;80;86;89;90` for CUDA 12 and `75;80;86;89;90;120a;121a` for CUDA 13.)
2. **Build a custom `strata-glimmer` for sm_60 from source.**
   - Source is in `/home/nui/dev/strata/Strata` `origin/main` (`engine/src/glimmer/`, `tools/packaging/glimmer/build.py`, `engine/src/glimmer/CMakeLists.txt`).
   - The glimmer kernels **do** have pre-`sm_61` fallback branches (`#if defined(__CUDA_ARCH__) && (__CUDA_ARCH__ >= 610)` guards in `nc_kernels.cuh`, `glimmer_tc16.cuh`, `glimmer_dp4a_t16.cuh`, `glimmer_dp4a_pp.cuh`, `glimmer_bitplane_head.cuh`), so sm_60 may compile/run with the fallback paths, but this is **unvalidated**.
   - The gating constraint: the top-level `engine/CMakeLists.txt` says CUDA kernels need sm_80+ and refuses older arches. Build the glimmer target **standalone** (`engine/src/glimmer/CMakeLists.txt`) or otherwise bypass that guard, passing `-DCMAKE_CUDA_ARCHITECTURES=60` (or `CUDAARCHS=60`).
   - `tools/packaging/glimmer/build.py` has `CUDA_ARCHS = {"cuda13": "75;80;86;89;90;120a", "cuda12": "70;75;80;86;89;90"}`; you would need to add/extend a variant with `60` (CUDA 12.x, since CUDA 13 dropped sm_60). `MIN_DRIVER` for cuda12 is `575.51`; host driver is `580.196.11`.
   - No CUDA toolkit/`nvcc` on the host. A build container was being pulled (`nvidia/cuda:12.9.1-devel-ubuntu22.04` exists on Docker Hub and network is reachable; the pull was cancelled since the 1060 workaround succeeded). Host has cmake 4.5.2, ninja 1.13.2, gcc 16.2.1, 8 CPUs, ~169 GB free disk, ~28 GiB available RAM.
   - After building, wire the custom binary into Strata. The generated glimmer config already supports:
     - `GLIMMER_EXE=/absolute/path/to/strata-glimmer` (entrypoint defaults to `component:strata-glimmer`),
     - `GLIMMER_LIB_DIRS=<colon/comma-separated lib dirs>` (server prepends them to `LD_LIBRARY_PATH`; the engine's CUDA runtime libs ship beside the binary in its package dir, so mount the whole package dir and point at it),
     - and for a P100 attempt set `GLIMMER_GPU: "0"`, drop/empty `GLIMMER_CPU_FFN` (or set an explicit value), and restore P100 guard defaults (`min_free_vram_mib: 15000`, `STRATA_PREFLIGHT_GPU=0`).
   - Strata server behavior (`/opt/strata/terminal/serve/server.py`): `with_component_engine()` passes an **absolute** `exe` path through untouched (only `component:strata-engine` references are resolved), so a custom absolute exe is feasible; `lib_dirs` are applied to `LD_LIBRARY_PATH`.
3. **Model arg pass-through:** `strata-glimmer` configs go through `serve/glimmer_kind.py` / `serve/muse_kind.py`; `cfg["args"]` is passed verbatim (no automatic fit/rewriting like Qwen4), so `--cpu-ffn`, `--ctx`, `--kv`, `--draft`, `--draft-k` can be set directly. `--info` on the engine accepts the local model and local Q4_K drafter despite catalog pin mismatch.
4. **After a working sm_60 build:** verify `/data/install/strata-muse-glimmer-1.5-30b-gsq-rco-iq3_xxs.log` shows `arch=pascal` with no `FAIL`, then run a chat through `:8090`, test VRAM fit (30B IQ3_XXS is roughly the P100's 16 GB budget; `--cpu-ffn auto` may still be needed), and confirm switching to/from the Qwen4 models.

---

## Useful commands / paths

- Strata stack: `cd ~/dev/strata && docker compose config -q && docker compose up -d --force-recreate strata`
- Health/model list: `curl -s http://127.0.0.1:8090/health | jq .` and `curl -s http://127.0.0.1:8090/models | jq '.data[].id'`
- Load/unload: `curl -s -X POST http://127.0.0.1:8090/v1/load -H 'Content-Type: application/json' -d '{"model":"muse-glimmer-1.5-30b-gsq-rco-iq3_xxs"}'`
- Glimmer engine log (inside container): `/data/install/strata-muse-glimmer-1.5-30b-gsq-rco-iq3_xxs.log`
- Generated config: `/data/install/strata-muse-glimmer-1.5-30b-gsq-rco-iq3_xxs.json`
- Backups of original Strata files: `/tmp/opencode/strata-backups/`
- Weights: `/home/nui/llmaCPP/models/Muse-Glimmer-1.5-30B-GSQ-RCO-IQ3_XXS.gguf` (in-container `/models/...`)
- Drafter: `/home/nui/llmaCPP/models/dflash-Muse-Glimmer-1.5-30B-Q4_K.gguf`
- Anchor repo files: `gsq/entrypoint.sh` (`GLIMMER_*` handling), `gsq/preload-check.sh`, `gsq/router.py`, `docker-compose.yml`
- Host GPUs: GPU 0 Tesla P100 16 GB (`sm_60`), GPU 1 GTX 1060 6 GB (`sm_61`), driver 580.196.11
