# AGENTS.md — AI Agent Guidelines for llmaCPP

This file describes how AI coding agents (Copilot, Gemini, Claude, Cursor, etc.) should interact with this repository.

---

## What This Repository Is

`llmaCPP` is a **personal Docker deployment stack**. It orchestrates:

1. **`llama-server`** — Primary llama.cpp inference container on GPU 0 (Tesla P100, Port `8080`), image `llama-server:kmic-dec-05`.
2. **`llama-server-mini`** — Secondary llama.cpp inference container on GPU 1 (GTX 1060, Port `8081`), image `llama-server:ggml-dec26`.
3. **`llm-mobile`** — Web UI for server control, chat, benchmarking, and ComfyUI gateway (Port `8000`).
4. **`comfyUI`** — Image generation container (Port `8188`) integrated via `llm-mobile`.

The primary artifact is [`docker-compose.yml`](docker-compose.yml). Everything else (`source-kmic-68/`, `source-ggml/`, `source-thetom/`, `models/`, `compose-backup/`, `script/`) is supporting material.

**Runtime builds:**
- **Primary — Kmic-68 P100 fork** (`source-kmic-68/` @ `p100-optimizations`, `4990369e6`, image `llama-server:kmic-dec-05`): P100/sm_60-tuned CUDA kernels, built **sm_60-only**. No TurboQuant; use `q4_0` KV. Router mode and MTP are supported. A/B on Swift-1.5-27B @ 64k: ~2.1x prefill and ~1.6x decode vs TheTom. The build patch disables the fused GDN path for `qwen35moe` (it faults on sm_60); other architectures keep the tuned path.
- **Secondary — upstream ggml-org** (`source-ggml/` @ `master`, `9835ebd03`, image `llama-server:ggml-dec26`): built `CUDA_DOCKER_ARCH="60;61"` for the 1060. No TurboQuant; use `q4_0` KV. MTP (`draft-mtp`) and router mode are supported. Handles `q4_0`/`q8_0` K/V directly in the FA tile kernel (no per-prefill f16 cache conversion). A/B on gemma-4-E4B @ 131k vs TheTom: ~1.72x prefill and slightly better decode; still trails Kmic on P100 speed (tested Dec 26 on `ggml-dec26`), so keep the primary on Kmic.
- **Rollback — TheTom fork** (`source-thetom/` @ `feature/turboquant-kv-cache`, `643956891`): TurboQuant KV (`turbo4/3/2`), MTP, router mode, per-preset GPU split. Kept as the mini/primary rollback.

---

## Repository Layout at a Glance

```
llmaCPP/
├── docker-compose.yml        # ← PRIMARY FILE. Edit this to change the running config.
├── models/
│   ├── models.ini            # Primary (Kmic) presets: q4_0 KV, no turbo
│   ├── modelg.ini            # Secondary (ggml) presets: q4_0 KV
│   └── *.gguf                # Binary model weights (git-ignored)
├── source-kmic-68/           # Kmic-68 P100 fork build source (git-ignored) — primary image
├── source-ggml/              # Upstream ggml-org build source (git-ignored) — mini image
├── source-thetom/            # TheTom fork build source (git-ignored) — rollback
├── script/                   # build-kmic.sh, build-ggml.sh, build-thetom.sh, bench-image-ab.sh
├── llm_bench.db              # SQLite benchmark data (persisted via volume)
└── compose-backup/           # Archived compose configs, DO NOT delete, useful for reference
```

---

## Key Rules for Agents

### 1. `docker-compose.yml` is the source of truth
- All changes to container configs, runtime parameters, ports, or volumes happen **only** in `docker-compose.yml`.
- Do **not** hand-edit files inside `source-kmic-68/`, `source-ggml/`, or `source-thetom/`. All are git-ignored build sources. The only sanctioned source edits are the `<algorithm>` include and the fused-GDN `qwen35moe` guard that `script/build-kmic.sh` applies to `source-kmic-68/src/llama-context.cpp`; everything else belongs in the INI or compose file.

### 2. Models directory is git-ignored
- `models/` contains large binary GGUF files. Never suggest committing them.
- When referencing model paths, always use `/models/<filename>.gguf` (as mounted inside the container).

### 3. Two llama-server instances
The stack runs **two** independent `llama-server` containers:

| Service | Container Name | Host Port | GPU | Image | INI Config | Role |
|---|---|---|---|---|---|---|
| `llama-server` | `llm-server` | 8080 | GPU 0 (Tesla P100) | `llama-server:kmic-dec-05` | `models.ini` (q4_0) | Primary inference |
| `llama-server-mini` | `llm-server-mini` | 8081 | GPU 1 (GTX 1060) | `llama-server:ggml-dec26` | `modelg.ini` (q4_0) | Secondary inference |

Both share the `/models` volume. Each has its own `command:` section and model preset file.

### 4. llama-server command-line flags
Server-level flags live in the `command:` key; model-level flags (cache types, draft settings) live in the INI. Common flags:

| Flag | Purpose |
|---|---|
| `--models-preset <path>` | Path to the model preset INI file (e.g., `/models/models.ini`) |
| `-m <path>` | Model file path (overridden by INI presets) |
| `--mmproj <path>` | Multimodal vision projector |
| `--alias <name>` | Model alias for API calls |
| `--host 0.0.0.0` | Bind to all interfaces |
| `--port 8080` | Listening port (inside container) |
| `--n-gpu-layers -1` | Offload all layers to GPU |
| `--ctx-size <n>` | Context window size in tokens |
| `--flash-attn on` | Enable flash attention |
| `--cache-type-k / --cache-type-v` | KV cache quantization. Kmic and upstream ggml: `q4_0`, `q8_0`, `f16`. TheTom (rollback) adds `turbo4/3/2/5/6` |
| `--ubatch-size <n>` | Physical micro-batch size |
| `--threads <n>` | CPU threads |
| `--load-mode mlock` | Load + lock model in RAM/VRAM (replaces deprecated `--no-mmap` + `--mlock`) |
| `--device <dev1,dev2,..>` | Comma-separated devices for offloading (e.g. `CUDA0,CUDA1`); override per preset in the INI |
| `--split-mode {none,layer,row,tensor}` | Layer/row/tensor split across multi-GPU (`none` = single GPU) |
| `--tensor-split N0,N1,N2` | Fraction of model per GPU (e.g. `5,1` for a ~5:1 split) |
| `--main-gpu INDEX` | Primary GPU for intermediates/KV (default `0`) |
| `--repeat-penalty <f>` | Repetition penalty |
| `-np <n>` | Number of parallel slots (concurrent requests) |
| `--spec-type draft-mtp` | Speculative decoding with a built-in or sidecar MTP head (`draft-dflash` also supported) |
| `--spec-draft-model / -md` | Sidecar draft/MTP/dflash model path |
| `--spec-draft-ngl / --spec-draft-ubatch-size` | Draft context GPU layers / ubatch |
| `--spec-draft-type-k / --spec-draft-type-v` | Draft context KV types |
| `--fit on` | Auto-adjust unset args to fit VRAM (Kmic default: on) |
| `--models-max <n>` | Router: max simultaneously loaded models |

`llama-server-mini` uses identical flags but targets GPU 1 via `device_ids: ['1']` in the `deploy.resources` section.

### Multi-GPU split (primary only, per-preset)
- The primary exposes both GPUs (`device_ids: ['0', '1']`). Whether a model splits is decided **per preset in `models.ini`**, not in the compose `command:`.
- Current `models.ini` `[*]` sets `device = CUDA0`, `split-mode = none`, so every preset runs on the P100 alone. Swift-1.5-27B at 64k with q4_0 KV fits (~14.1 GiB).
- To split, override in that preset: `device = CUDA0,CUDA1`, `split-mode = layer` (or `tensor`), `tensor-split = 5,1`, `main-gpu = 0`.
- **Gotcha:** CLI command args BEAT INI preset values. Only the INI `[*]` section is overridable per-model — put multi-GPU defaults in `[*]`, never set `--device`/`--split-mode` in the compose `command:`.
- The Kmic image is sm_60-tuned. Splitting onto the sm_61 1060 works (minor-version binary compatibility) but is not tuned; keep the mini on the ggml build.
- Coexistence rule: primary single-GPU + mini E4B on the 1060 works; a primary 27B split (≈4.8 GiB on the 1060) + mini conflict on the 6 GB card — keep the mini idle for 27B sessions.

### 5. KV cache type guidance
Neither the primary (Kmic) nor the mini (upstream ggml) has **TurboQuant**. Their cache types are `f32`, `f16`, `bf16`, `q8_0`, `q4_0`, `q4_1`, `iq4_nl`, `q5_0`, `q5_1`; use `q4_0` for both K and V. `turbo*` exists only in the TheTom rollback image.

| Type | Approx compression | Notes |
|---|---|---|
| `q4_0` | ~4-bit | Kmic and ggml default; fastest tuned path on the P100 |
| `q8_0` | ~8-bit | Better quality, more VRAM; Kmic also compiles FA for it |
| `f16` | 16-bit | No compression, highest quality |
| `turbo4` | ~4-bit | TheTom rollback only |
| `turbo3` | ~3-bit | TheTom rollback only |
| `turbo2` | ~2-bit | TheTom rollback only, aggressive |

### 6. GPU device allocation
- **`llama-server`** exposes `device_ids: ['0','1']` → Tesla P100 (16 GB) + GTX 1060 (6 GB). It runs the sm_60 Kmic image; current presets stay on the P100.
- **`llama-server-mini`** uses `device_ids: ['1']` → GTX 1060 (6 GB), upstream ggml image.
- Always verify VRAM budget fits the model + KV cache before changing parameters. The 1060 is the tight resource: it hosts the mini's E4B (≈5.5 GiB) *or* a primary 27B split (≈4.8 GiB), not both.
- The Kmic image must be built with `CUDA_DOCKER_ARCH=60` only; adding `61` silently disables the P100 tuning (`__CUDA_ARCH_LIST__ == 600`).

### 7. `llm-mobile` environment variables
When editing the `llm-mobile` service:

| Variable | Meaning |
|---|---|
| `LLM_COMPOSE_DIR` | Path **inside the container** to the llmaCPP directory (mapped via volume) |
| `LLM_PROJECT_NAME` | Docker Compose project name used to control containers |
| `COMFYUI_HOST` | Host:port for the ComfyUI image generation service |
| `STRATA_URL` | Base URL of the Strata server (`http://host.docker.internal:8090`); port **8090** is what identifies a Strata server to the app, not the hostname |
| `STRATA_API_KEY_FILE` | Legacy path to Strata's API key (state dir is mounted read-only at `/run/strata-state`; key file is `api-key`). Strata is keyless by default and ignores the header, so this file is optional now |
| `LLM_IDLE_UNLOAD_ENABLED` | `"1"`/`"0"` — master switch for the LLM idle-unload watchdog (code default `1`; **not set in compose**). A bench session once disabled it via a `/tmp` compose override, which left the benchmark Judge model resident indefinitely; that override was dropped 2026-12-13. |
| `LLM_IDLE_UNLOAD_SECONDS` | Idle timeout before the watchdog unloads resident models (code default `600`; not set in compose). Benchmark grading now unloads its Judge explicitly in the llm-mobile runner (`services/judge/judge.py::unload_judge_model`), so the watchdog is the backstop, not the only cleanup path. |

### 7b. The Strata server the panel drives

Strata is **not** part of this stack — it is deployed from `~/dev/strata` (its own compose project,
port `8090`). `llm-mobile` reaches it over the published port and steers the container by name.

| Item | Value |
|---|---|
| Container | **`strata`** (same name it always had) |
| Image | `strata:0.2.28-qwen4-pascal` (was `ghcr.io/niko1221/strata:0.2.21-cuda12`, Inkling) |
| Model | Qwen4-35B-A3B Compact, 128K context, thinking on |
| Engine | `strata-q4-lite` 0.1.75.1, CUDA 12, sm_60 — all 10,240 experts resident in 8 GiB of the P100 |
| `llm-mobile` image | `llmacpp-llm-mobile:latest` — one image, one tag, the default compose build tag |
| Strata state volume | `/home/nui/dev/strata/Strata-data/state` → `/run/strata-state` (unchanged, key still shared) |

The panel's Strata row, its Chat/Benchmark tabs and its idle watchdog identify the Strata server by
**port 8090**, not the container name, so moving from Inkling to Qwen4 under the same name `strata`
needed no registry change at all. The only code change was raising `STRATA_STOP_TIMEOUT` to 120 s,
because a 34 GB model does not unload in 10 s and the SDK's timeout overrides the container's
`stop_grace_period`.

**VRAM: 14.1 of 16 GiB** on the P100 — Strata and the primary llama-server cannot both hold a model.
**RAM: ~27 of 31 GiB** — the newer engine locks the 20.3 GiB PLE table in RAM (see
`~/dev/strata/build-revision.md`), so while Strata is up there is no headroom for the primary to
load a big model either.

### 7c. `script/update-models.sh` — the agent configs, not the servers

`./script/update-models.sh` syncs the **model lists of the running servers** into the local agent
configs. It does not touch `models.ini` / `modelg.ini`, compose, or any server: a new model shows
up in the agents because it is served, not because the file says so.

| Endpoint | Default | Auth | Provider key written |
| --- | --- | --- | --- |
| Primary (llama-server) | 127.0.0.1:8080 | none | `llama-cpp1` / hermes `LocalA` |
| Secondary (llama-server-mini) | 127.0.0.1:8081 | none | `llama-cpp2` / hermes `LocalB` |
| Strata | 127.0.0.1:8090 | keyless (optional key) | `strata` / hermes `Strata` |

Files it rewrites (each copied to `<file>.bak` first):

| File | What changes |
| --- | --- |
| `~/.config/opencode/opencode.jsonc` | `provider.<key>.options` (baseURL, apiKey, timeout) and the whole `models` object for the three providers |
| `~/.pi/agent/models.json` | `providers.<key>` (baseUrl, apiKey, `compat`, and the whole `models` array) |
| `~/.hermes/config.yaml` | the `providers:` block only — `LocalA`, `LocalB`, `Strata` |

Notes that matter when running it:

- **The Hermes file is edited as text, not through a YAML dump.** A round-trip would destroy the
  hundreds of comments and hand-tuning in that 700-line file, so only the `providers:` block is
  rebuilt, and inside it only those three provider entries; every other byte is left alone.
  Verified: after a run, everything before `providers:` and the 170 lines after it are identical,
  and `providers` is the only one of the 73 top-level keys that changed.
- **Strata is keyless by default**: the script probes Strata without a key first and writes
  `apiKey: not-needed` into all three configs when it answers. No key file is required.
  If Strata is switched back to API-key auth (401/403), the script falls back to `STRATA_API_KEY`,
  `--strata-key`, or `--strata-key-file <path>` (default:
  `~/dev/strata/Strata-data/state/api-key`) and writes that key to all three configs instead;
  if no key can be read, it keeps the existing Strata provider rather than blanking it.
- `--dry-run` prints the resulting `strata` provider for each file and the Hermes block, and
  touches nothing.
- Context sizes come from each server's own `/v1/models`: `status.args`/`preset` for
  llama-server, and `limit.context` → `max_context_length` → `context_length` for Strata, whose
  `context_length` is the *loaded* context rather than the ceiling. Output limits default to 8192
  (Strata's advertised `limit.output` when it has one, clamped to the context).
- Strata's providers also carry the reasoning levels (`off`/`low`/`high`/`xhigh` for OpenCode
  variants, `supportsReasoningEffort` and `reasoning` for Pi, `reasoning_effort: low` for
  Hermes), matching what llmMobile sends by default. A model the user picked as
  `default_model` keeps that spot as long as it is still served.
- Model *names* come from a `KNOWN_NAMES` map plus regexes; new families get the generic
  treatment, so add an entry when a common model reads badly.

### 8. `compose-backup/` is read-only reference
- Do **not** delete or overwrite files in `compose-backup/`.
- When experimenting with a new configuration, copy the active `docker-compose.yml` to `compose-backup/` with a descriptive name **before** modifying it.
- Naming convention: `docker-compose-<model-shortname>[-variant].yml`

---

## How to Switch Models

### Primary Server (Kmic / P100)
1. Copy current `docker-compose.yml` to `compose-backup/docker-compose-<description>.yml`
2. Edit `models/models.ini` (use `q4_0` KV; `turbo*` is invalid on the Kmic image)
3. Use the llm-mobile UI to reload the INI and load the new model
4. Rebuild with `./script/build-kmic.sh --deploy` if the source image changed

### Secondary Server (ggml / 1060)
1. Edit `models/modelg.ini` (use `q4_0` KV; `turbo*` is invalid on the ggml image)
2. Use the llm-mobile UI to reload the INI and load the new model on the secondary GPU
3. Rebuild with `./script/build-ggml.sh` if the source image changed (rollback image: `./script/build-thetom.sh`)

To change server-level parameters (threads, slots, etc.), edit the `command:` section of the respective service in `docker-compose.yml`. Cache types and other model-level flags belong in the INI. Then restart:
```bash
docker compose up -d --force-recreate llama-server     # Restart primary only
docker compose up -d --force-recreate llama-server-mini # Restart secondary only
```

---

## 9. MTP weight swap + A/B benchmark (Qwen4-35B-A3B GSQ-RCO IQ3_XXS)

New shard1 (Dec 12, improved MTP drafter) is now the active model in `models/`. Old shard1 (Dec 7) archived to `models/old-mtp-weights/`. `models.ini` Qwen4 preset uses `spec-draft-n-max = 2`.

See [`docs/mtp-ab-procedure.md`](docs/mtp-ab-procedure.md) for the full reversible procedure: swap shard 1 between old and new MTP weights, re-prep Strata's MTP draft pack with `tools/mtp_qwen4_rt.py` (not `mtp_rt.py` — the GSQ shard's `nextn.*` tensors are Q4_K), and run the hotrod-style benchmark harness at `benchmark_results/mtp-ab/bench_ab.py` against both `llama-server` (:8080) and Strata (:8090).

Key rules:
- Use real `mv` (same filesystem), **no symlinks** — relative symlinks escape the `/models` mount inside containers.
- Shard 1 (~15.5 GB) carries the MTP drafter head; shard 2 (PLE table) and `gsq-iq3/` symlinks are never touched.
- Strata and llama-server share the P100 (~15.5 GB VRAM needed) — unload llama-server before loading Strata.
- Never disable `STRATA_MIN_FREE_RAM_MIB: "18000"`; Strata mlocks ~10.7 GB PLE + ~11 GB expert arena.
- Old weights and packs are never deleted — rollback is `mv` back.

## Checklist Before Editing `docker-compose.yml`

- [ ] The target model file exists in `models/`
- [ ] VRAM is sufficient for the target GPU (`--n-gpu-layers -1` requires full model VRAM + KV cache)
- [ ] If using a vision model, `--mmproj` points to the correct projector file
- [ ] Use `--load-mode mlock` (NOT the deprecated `--no-mmap`/`--mlock`)
- [ ] If a model should split across both GPUs, set `device`/`split-mode`/`tensor-split` in the matching INI preset (defaults live in `[*]`), not in the compose `command:`
- [ ] Context size is within GPU memory budget (larger ctx = more VRAM cache)
- [ ] `LLM_PROJECT_NAME` in `llm-mobile` matches the Compose project name used when deploying
- [ ] If adding a new GPU-heavy service, verify `device_ids` doesn't conflict with existing allocations
- [ ] Primary uses the Kmic image with `q4_0` KV; mini uses the ggml image with `q4_0` KV; `turbo*` is invalid on either
- [ ] `qwen35moe` models need the fused-GDN guard (applied by `script/build-kmic.sh`); without it they fault in `ggml_cuda_op_gated_delta_net_fused_cache` on sm_60
- [ ] Primary image builds with `CUDA_DOCKER_ARCH=60` only (sm_60); mini image builds with `CUDA_DOCKER_ARCH="60;61"`
- [ ] `source-kmic-68/`, `source-ggml/`, and `source-thetom/` are build sources — only the documented `script/build-*.sh` patches are allowed

---

## Do Not Touch

| Path | Reason |
|---|---|
| `source-kmic-68/` | Kmic-68 P100 fork clone the primary image is built from (git-ignored, rebuilt via Docker) |
| `source-ggml/` | Upstream ggml-org clone the mini image is built from (git-ignored, rebuilt via Docker) |
| `source-thetom/` | TheTom fork clone used for the rollback image (git-ignored, rebuilt via Docker) |
| `models/*.gguf` | Binary model weights, git-ignored |
| `.git/` | Version control internals |
