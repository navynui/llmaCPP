# AGENTS.md — AI Agent Guidelines for llmaCPP

This file describes how AI coding agents (Copilot, Gemini, Claude, Cursor, etc.) should interact with this repository.

---

## What This Repository Is

`llmaCPP` is a **personal Docker deployment stack**. It orchestrates:

1. **`llama-server`** — Primary llama.cpp (upstream ggml-org) inference container on GPU 0 (NVIDIA GeForce RTX 3060 12 GB, sm_86, Port `8080`), image `llama-server:ggml-jan02`.
2. **`llm-mobile`** — Web UI for server control, chat, benchmarking, and ComfyUI gateway (Port `8000`).
3. **`comfyUI`** — Image generation container (Port `8188`) integrated via `llm-mobile`.

The primary artifact is [`docker-compose.yml`](docker-compose.yml). Everything else (`source-ggml/`, legacy fork sources, `models/`, `compose-backup/`, `script/`) is supporting material.

**Hardware (current):** single **NVIDIA GeForce RTX 3060 12 GB** (`GA106`, sm_86, CUDA compute 8.6), host driver `580.196.11`, CachyOS, 31 GiB RAM. The Intel UHD 630 iGPU drives the motherboard HDMI and is not a CUDA device. The old Tesla P100 16 GB (sm_60) and GTX 1060 6 GB (sm_61) were removed on 2026-12-30; there is no second GPU and no `llama-server-mini` service anymore.

**Runtime build — Primary (upstream ggml-org):**
- **`source-ggml/`** (HEAD `1642219b9`, 2027-01-02; image `llama-server:ggml-jan02`, upstream build `b13897-1642219b9`): upstream llama.cpp (`https://github.com/ggml-org/llama.cpp`), built for **sm_86 only** via `.devops/cuda.Dockerfile --target server --build-arg CUDA_DOCKER_ARCH=86`. Supports router mode (`--models-preset /models/models.ini`, `--models-max 1`), MTP (`draft-mtp`), DFlash, MoE expert cache, `--ple`/`--shard`, reasoning effort, and tools.
- Build via `./script/build-ggml.sh` (retargeted to sm_86 and the primary `llama-server` service, including `--deploy`). Legacy P100/1060 settings are retired.
- **Rollback / legacy**: `source-betelgeuse/` (`main` @ `f9ae1a96c`, image `llama-server:betelgeuse-dec30`) and the other retired sources (`source-kmic-68/`, `source-thetom/`) are history/rollback only. Betelgeuse was slower on decode than `ggml-jan02` for Swift-Qwen4 (see `docs/qwen4-swift-ggml-tuning-2027-01-02.md`); its images (`kmic-dec-05`, `thetom-*`) and the old Betelgeuse build script are not used by the active compose.

---

## Repository Layout at a Glance

```
llmaCPP/
├── docker-compose.yml        # ← PRIMARY FILE. Edit this to change the running config.
├── Dockerfile.betelgeuse     # Legacy multi-stage build (Betelgeuse rollback image, sm_86)
├── models/
│   ├── models.ini            # Primary (ggml-jan02) router presets
│   └── *.gguf                # Binary model weights (git-ignored)
├── source-ggml/              # Active upstream ggml-org source (git-ignored)
├── source-betelgeuse/        # Rollback Betelgeuse build source + pinned basinkv/ (git-ignored)
├── source-kmic-68/           # Retired Kmic-68 P100 fork source (git-ignored)
├── source-thetom/            # Retired TheTom fork source (git-ignored)
├── script/                   # build-ggml.sh (primary), build-betelgeuse.sh (rollback), bench/update scripts
├── llm_bench.db              # SQLite benchmark data (persisted via volume)
└── compose-backup/           # Archived compose configs, DO NOT delete, useful for reference
```

---

## Key Rules for Agents

### 1. `docker-compose.yml` is the source of truth
- All changes to container configs, runtime parameters, ports, or volumes happen **only** in `docker-compose.yml`.
- Do **not** hand-edit files inside `source-ggml/`, `source-betelgeuse/`, or the retired fork sources. All are git-ignored build sources; put configuration in the compose file or `models/models.ini`.

### 2. Models directory is git-ignored
- `models/` contains large binary GGUF files. Never suggest committing them.
- When referencing model paths, always use `/models/<filename>.gguf` (as mounted inside the container).

### 3. One llama-server instance
The stack runs **one** inference container on the single RTX 3060:

| Service | Container Name | Host Port | GPU | Image | INI Config | Role |
|---|---|---|---|---|---|---|
| `llama-server` | `llm-server` | 8080 | GPU 0 (RTX 3060 12 GB) | `llama-server:ggml-jan02` | `models.ini` | Primary/router inference |

`llama-server-mini` (GTX 1060, port 8081) was removed on 2026-12-30. `models/modelg.ini` is no longer referenced by compose.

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
| `--n-gpu-layers -1` / `ngl = 99` | Offload all layers to GPU |
| `--ctx-size <n>` / `c = <n>` | Context window size in tokens |
| `--flash-attn on` | Enable flash attention (keep in INI for router presets) |
| `--cache-type-k / --cache-type-v` / `ctk` / `ctv` | KV cache quantization. Current Qwen4/Swift presets use `q4_0` (q8_0 K OOMs with 2048 MiB cache at 147456 ctx) |
| `--ubatch-size <n>` | Physical micro-batch size |
| `--threads <n>` | CPU threads |
| `--load-mode none\|mlock` | Model load mode (Qwen presets override `[*]` mlock with `none`) |
| `--lazy-mode on\|off` | Lazy loading (`off` for Qwen presets) |
| `--override-tensor` / `ot` | Per-tensor buffer placement (e.g. `per_layer_token_embd=CPU`) |
| `--n-cpu-moe` / `ncmoe` | Number of MoE experts/layers kept on CPU |
| `--moe-cache-mib <n>` | Expert cache size in MiB (Qwen4/Swift presets use `2048`) |
| `--no-mmproj-offload` / `no-mmproj-offload = 1` | Keep vision projector on CPU (required for Qwen4 with 2048 MiB expert cache on 12 GB) |
| `--ple <file>` | Split PLE shard (`--shard` alias) |
| `--reasoning` / `--reasoning-preserve` | Reasoning-mode controls |
| `--device CUDA0` | Single CUDA device (only GPU 0 exists) |
| `--main-gpu 0` | Primary GPU for intermediates/KV |
| `--repeat-penalty <f>` | Repetition penalty |
| `-np <n>` | Number of parallel slots (concurrent requests) |
| `--spec-type draft-mtp\|draft-dflash` | Speculative decoding with MTP or DFlash draft |
| `--spec-draft-model / -md` | Sidecar draft/MTP/dflash model path |
| `--spec-draft-ngl` / `--spec-draft-n-max` / `--spec-draft-p-min` | Draft context GPU layers / draft depth / acceptance threshold |
| `--spec-draft-type-k / --spec-draft-type-v` | Draft context KV types |
| `--fit on` | Auto-adjust unset args to fit VRAM |
| `--models-max <n>` | Router: max simultaneously loaded models |
| `--tools all` + `--allow-unauthenticated-tools` | Tool-call support on trusted LAN (unauthenticated allowed) |

### 5. Single GPU — no multi-GPU split
- `llama-server` reserves `device_ids: ['0']` → the RTX 3060 12 GB only.
- `models.ini` `[*]` sets `device = CUDA0`, `split-mode = none`, `main-gpu = 0`; every preset runs on the one GPU. There is no multi-GPU split anymore; presets tune GPU/CPU expert placement (`ncmoe`, `moe-cache-mib`, `ot = per_layer_token_embd=CPU`).
- **Gotcha:** CLI command args BEAT INI preset values. Put shared defaults in the INI `[*]` section, not in the compose `command:`.
- 12 GB VRAM is the hard budget: a Qwen4-35B-A3B preset (with expert cache + KV) and Strata cannot both hold their models at once.

### 6. KV cache type guidance
- Current Qwen4/Swift presets use `q4_0` for K and V. Flash attention supports `q4_0`, `q8_0`, `f16`, `bf16`, `f8_e4m3`; `q8_0` K did not fit alongside the 2048 MiB expert cache at 147,456 ctx on the 12 GB card.
- Legacy fork guidance (TurboQuant `turbo4/3/2`) applies only to the retired TheTom image and is not relevant to the active server.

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
| Image | `strata:0.2.44-qwen4-pascal-gsqmtp` |
| Model | Qwen4-35B-A3B GSQ-RCO IQ3_XXS (`swift-qwen4-35b-a3b-gsq-rco-iq3_xxs` loaded, `qwen4-35b-a3b-gsq-rco-iq3_xxs` available), 147,456 context |
| Engine | `strata-q4-lite` 0.1.94, CUDA 12, sm_60–sm_89 + PTX, runs on the RTX 3060 (sm_86) |
| `llm-mobile` image | `llmacpp-llm-mobile:latest` — one image, one tag, the default compose build tag |
| Strata state volume | `/home/nui/dev/strata/Strata-data/state` → `/run/strata-state` (key preserved) |

Tuning on the RTX 3060 (2026-12-30): `STRATA_MIN_FREE_RAM_MIB=18000`,
`STRATA_MIN_FREE_VRAM_MIB=11000`, `VRAM_RESERVE_MIB=1024`, `VISION_ELASTIC_MIB=2560`,
`--expert-cache auto`, lazy start, idle unload 900 s. The expert cache fits 5,540 slots /
~6.08 GiB (~54% of 10,240 experts); after a Qwen4 load the 3060 is at ~11,119 MiB used /
~791 MiB free. The panel identifies a Strata server by **port 8090**, not the container name,
so image updates need no registry change.

**VRAM: ~11.1 of 12.2 GiB** on the RTX 3060 — Strata and the primary llama-server cannot both
hold a model. Unload one before loading the other.
**RAM: ~28.8 of 31 GiB** while Strata is loaded; keep host headroom and avoid parallel GPU
workloads.

### 7c. `script/update-models.sh` — the agent configs, not the servers

`./script/update-models.sh` syncs the **model lists of the running servers** into the local agent
configs. It does not touch `models.ini`, compose, or any server: a new model shows
up in the agents because it is served, not because the file says so.

| Endpoint | Default | Auth | Provider key written |
| --- | --- | --- | --- |
| Primary (llama-server) | 127.0.0.1:8080 | none | `llama-cpp1` / hermes `LocalA` |
| Strata | 127.0.0.1:8090 | keyless (optional key) | `strata` / hermes `Strata` |

Files it rewrites (each copied to `<file>.bak` first):

| File | What changes |
| --- | --- |
| `~/.config/opencode/opencode.jsonc` | `provider.<key>.options` (baseURL, apiKey, timeout) and the whole `models` object for the providers |
| `~/.pi/agent/models.json` | `providers.<key>` (baseUrl, apiKey, `compat`, and the whole `models` array) |
| `~/.hermes/config.yaml` | the `providers:` block only — `LocalA`, `Strata` (removes stale `LocalB`; OpenCode/Pi stale `llama-cpp2` is also removed) |

Notes that matter when running it:

- **The Hermes file is edited as text, not through a YAML dump.** A round-trip would destroy the
  hundreds of comments and hand-tuning in that 700-line file, so only the `providers:` block is
  rebuilt, and inside it only the served provider entries; every other byte is left alone.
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

### Primary Server (ggml-jan02 / RTX 3060)
1. Copy current `docker-compose.yml` to `compose-backup/docker-compose-<description>.yml`
2. Edit `models/models.ini` (router preset file; keep `device = CUDA0`, `split-mode = none`)
3. Use the llm-mobile UI to reload the INI and load/unload the model
4. Rebuild with `./script/build-ggml.sh --tag <tag> --deploy` if the source image changed

To change server-level parameters (threads, slots, etc.), edit the `command:` section of the
`llama-server` service in `docker-compose.yml`. Cache types and other model-level flags belong in
the INI. Then restart:
```bash
docker compose up -d --force-recreate llama-server
```

---

## 9. MTP weight swap + A/B benchmark (Qwen4-35B-A3B GSQ-RCO IQ3_XXS)

New shard1 (Dec 12, improved MTP drafter) is now the active model in `models/`. Old shard1 (Dec 7) archived to `models/old-mtp-weights/`. `models.ini` Qwen4 presets use `spec-draft-n-max = 2`.

See [`docs/mtp-ab-procedure.md`](docs/mtp-ab-procedure.md) for the full reversible procedure: swap shard 1 between old and new MTP weights, re-prep Strata's MTP draft pack with `tools/mtp_qwen4_rt.py` (not `mtp_rt.py` — the GSQ shard's `nextn.*` tensors are Q4_K), and run the hotrod-style benchmark harness at `benchmark_results/mtp-ab/bench_ab.py` against both `llama-server` (:8080) and Strata (:8090).

Key rules:
- Use real `mv` (same filesystem), **no symlinks** — relative symlinks escape the `/models` mount inside containers.
- Shard 1 (~15.5 GB) carries the MTP drafter head; shard 2 (PLE table) and `gsq-iq3/` symlinks are never touched.
- Strata and llama-server share the single RTX 3060 (~12 GB VRAM) — unload llama-server before loading Strata.
- Never disable `STRATA_MIN_FREE_RAM_MIB: "18000"`; Strata mlocks ~10.7 GB PLE + ~11 GB expert arena.
- Old weights and packs are never deleted — rollback is `mv` back.

## Checklist Before Editing `docker-compose.yml`

- [ ] The target model file exists in `models/`
- [ ] VRAM is sufficient for the RTX 3060 12 GB (`--n-gpu-layers -1` requires full model VRAM + KV cache)
- [ ] If using a vision model, `--mmproj` points to the correct projector file
- [ ] Use the load mode required by the preset (`mlock` default in `[*]`, `none` for Qwen4 presets)
- [ ] Only `device_ids: ['0']`; no multi-GPU split settings
- [ ] Context size is within GPU memory budget (larger ctx = more VRAM cache)
- [ ] `LLM_PROJECT_NAME` in `llm-mobile` matches the Compose project name used when deploying
- [ ] If adding a new GPU-heavy service, verify `device_ids` doesn't conflict with the single GPU (and with Strata)
- [ ] Primary uses the `ggml-jan02` image with `q4_0` KV (no TurboQuant on active presets)
- [ ] Build with `./script/build-ggml.sh` (sm_86 only); `source-ggml/` is the active source
- [ ] `source-ggml/` is a build source — no hand edits; keep configuration in compose/INI
- [ ] `mmproj` stays on CPU for Qwen4 (`no-mmproj-offload = 1`) when using the 2048 MiB expert cache

---

## Do Not Touch

| Path | Reason |
|---|---|
| `source-ggml/` | Active upstream ggml-org clone the primary `ggml-jan02` image is built from (git-ignored, rebuilt via Docker) |
| `source-betelgeuse/` | Rollback Betelgeuse fork clone (git-ignored, rebuilt via Docker); includes pinned `basinkv/` |
| `source-kmic-68/` | Retired Kmic-68 P100 fork clone (git-ignored, historical) |
| `source-thetom/` | Retired TheTom fork clone (git-ignored, historical) |
| `models/*.gguf` | Binary model weights, git-ignored |
| `.git/` | Version control internals |
