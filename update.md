# llmaCPP Source Update Log

## Current State — 2026-12-30

| Item | Value |
|---|---|
| Primary source | `source-betelgeuse/` @ `main`, commit `f9ae1a96c` (`v0.10.1-116-gf9ae1a96c`) + pinned BasinKV `b57cbb9e` |
| Primary image | `llama-server:betelgeuse-dec30` |
| Legacy sources (retired) | `source-kmic-68/` @ `p100-optimizations` `4990369e6`; `source-ggml/` @ `master` `9835ebd03`; `source-thetom/` @ `feature/turboquant-kv-cache` `643956891` |
| Legacy images (retired) | `llama-server:kmic-dec-05`, `llama-server:ggml-dec26`, `llama-server:thetom-nov8` |
| Primary | `llama-server` → `llm-server`, port 8080, GPU 0 (RTX 3060 12 GB) |
| Secondary | **removed** — `llama-server-mini` (port 8081) deleted from `docker-compose.yml` |
| GPUs | 0 = NVIDIA GeForce RTX 3060 12 GB (sm_86); single GPU, P100 and GTX 1060 retired |
| Primary build arch | CUDA 13.3, `GGML_CUDA_ARCHITECTURES=86` / `CMAKE_CUDA_ARCHITECTURES=86` |
| Primary KV | `q4_0` / `q4_0` |
| Primary router | `--models-preset /models/models.ini --models-max 1` |
| Build tooling | `Dockerfile.betelgeuse`, `script/build-betelgeuse.sh` |

> `source/` no longer exists. `source-betelgeuse/` builds the primary (RTX 3060) image.
> `source-kmic-68/`, `source-ggml/`, and `source-thetom/` are retired Pascal-era sources kept only
> for history. The Tesla P100 and GTX 1060 were removed permanently on 2026-12-30.

---

## Update — 2026-12-30 (RTX 3060 12 GB single-GPU migration; Betelgeuse primary, `llama-server-mini` removed)

- **Hardware:** retired the Tesla P100 16 GB (sm_60) and GTX 1060 6 GB (sm_61).
  The host now has a single **NVIDIA GeForce RTX 3060 12 GB** (GA106, sm_86,
  PCI `01:00.0`). Driver stays `nvidia-580xx` `580.196.11` (supports sm_86; no
  driver change). Docker build uses CUDA 13.3; the Intel UHD 630 iGPU is not CUDA.
- **Strata:** retuned for the RTX 3060 in `~/dev/strata` (commit `a1ac953`):
  `STRATA_MIN_FREE_VRAM_MIB=11000`, `VRAM_RESERVE_MIB=1024`,
  `VISION_ELASTIC_MIB=2560`, `STRATA_MIN_FREE_RAM_MIB=18000`, `--expert-cache auto`,
  lazy start, idle unload 900 s. Verified `/health` 200 and Swift-Qwen4 load
  (~12.6 s, ~10.6 GiB VRAM) before unloading.
- **MQTT telemetry:** fixed in `~/dev/llmWEB` commit `f01af87` (pushed): the single
  RTX 3060 values are mapped into the legacy `tesla_p100_temp` topics; the removed
  GTX topics report 0.
- **Betelgeuse source:** cloned `source-betelgeuse/` (`main` @
  `f9ae1a96cfc2d0fe1d98818414d1e5e17f43936e`, `v0.10.1-116-gf9ae1a96c`) and added
  it to `.gitignore`. Pinned BasinKV at
  `b57cbb9e32d259c71356d2ab4ae47db08f2a8854` in `source-betelgeuse/basinkv`.
- **Build tooling:** added `Dockerfile.betelgeuse` and executable
  `script/build-betelgeuse.sh` (upstream `.devops/cuda.Dockerfile` expects
  `llama-server`, while CMake produces `bel-server`; the image copies `bel-server`,
  its `.so` libs and BasinKV, and symlinks `llama-server`). Build command:
  `docker build --build-arg CUDA_ARCH=86 --build-arg APP_REVISION=f9ae1a96c -f Dockerfile.betelgeuse --target runtime -t llama-server:betelgeuse-dec30 source-betelgeuse`.
- **Image:** `llama-server:betelgeuse-dec30` (ID `e7900f3adf91...`, 4.09 GB,
  GNU 13.3.0, sm_86 / CUDA 13.3). `--version` → `0.10.1 (build 1543, commit
  f9ae1a96c)`; `--list-devices` → `CUDA0: NVIDIA GeForce RTX 3060 (11909 MiB,
  11796 MiB free)`. Flags confirmed: `--models-preset`, `--models-max`,
  `--glimmer-mode`, `--reasoning-preserve`, `--lazy-mode`, `--moe-cache-mib`,
  `--ple`, `--allow-unauthenticated-tools`, `--fit`, `--flash-attn`.
- **Compose:** backed up pre-change compose to
  `compose-backup/docker-compose-2026-12-30-pre-betelgeuse-150439.yml`.
  `docker-compose.yml` now has `llama-server` (container `llm-server`, port 8080,
  image `llama-server:betelgeuse-dec30`, `device_ids: ['0']`, router mode
  `/models/models.ini`, `--models-max 1`) and `llm-mobile`; the
  `llama-server-mini` service (GTX 1060, port 8081) was removed. `docker compose
  config --services` → `llama-server`, `llm-mobile`.
- **Router / presets:** `/health` 200; `/v1/models` lists 7 presets. All 7 loaded
  and completed a prompt on the RTX 3060 (no OOM), then unloaded to 4 MiB idle VRAM:
  - `NVIDIA-Nemotron-Labs-3-Elastic-12B-A2B.i1-Q5_K_M.gguf` — 129.8 tok/s
  - `Nemotron-3.5-Bolt-E4B-DFlash-BF16.gguf` (DFlash) — 31.9 tok/s
  - `Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.gguf` — 46.1 tok/s (MTP, reasoning preserved)
  - `Swift-Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.gguf` — 49.2 tok/s (MTP, reasoning preserved)
  - `gemma-4-12B-it-qat-UD-Q4_K_XL.gguf` (MTP + mmproj, c=65536, ubatch 2048) — 70.6 tok/s
  - `Muse-Glimmer-1.5-30B-UD-IQ3_XXS.gguf` — 8.8 tok/s (32k ctx, no draft)
  - `Muse-Glimmer-1.5-30B-GSQ-RCO-IQ3_XXS.gguf` — 21.9 tok/s (32k ctx, no draft)
  Qwen4/Swift presets tuned in `models/models.ini` to `ncmoe = 25`,
  `moe-cache-mib = 1024`, `ubatch-size = 512`. The local Muse-Glimmer weights are
  Strata GSQ/UD IQ3 quants (not the Betelgeuse-Glimmer FQ4_G256 / 11285113248-byte
  IQ3 targets), and their 1.8 GB drafters OOM beside the 30B target on 12 GB; the
  presets now use `fit = 1` without speculative decoding and load successfully.
- **VRAM constraint:** Strata and `llama-server` cannot both hold models on the
  12 GB RTX 3060 (host has 31 GiB RAM). Keep one loaded at a time; both services
  are healthy and idle/unloaded after verification.
- **Agent configs:** updated `script/update-models.sh` to drop the secondary
  endpoint/port 8081, remove stale `llama-cpp2` / `LocalB` providers, and sync only
  `llama-cpp1` (:8080) and `strata` (:8090). Ran it; OpenCode/Pi now carry only
  `llama-cpp1` (7 Betelgeuse presets) + `strata` (2 Strata models), and Hermes has
  `LocalA` + `Strata`; Hermes auxiliary/delegation references to the removed
  `LocalB` were retargeted to `LocalA` (:8080) with `gemma-4-12B`.
- **Docs:** rewrote `README.md` and `AGENTS.md` for the single RTX 3060 +
  Betelgeuse stack; updated `docs/mtp-ab-procedure.md` for single 3060/12 GB;
  marked legacy Pascal docs/sweeps and `docs/llama-bench.md` historical;
  updated `benchmark_docs/` for the 12 GB ceiling and marked P100-era results
  historical; updated this log's Current State table.

---

## Update — 2026-12-26 (upstream ggml pull + rebuild `ggml-dec26` → mini; primary trial reverted to `kmic-dec-05`)

- `source-kmic-68/` unchanged at `4990369e6` (no commits ahead on
  `origin/p100-optimizations`). `source-ggml/` fast-forwarded `7b6f97fc5`
  (Dec 17, build 13436) → `9835ebd03` (Dec 26, build 13721), 285 upstream
  commits including Pascal MMQ dp4a layout refactor, MMVQ mat-vec grouping,
  older-driver internal-ops crash fix, and server/router/KV cache fixes.
- Built `CUDA_DOCKER_ARCH="60;61"`, target `server` →
  `llama-server:ggml-dec26` (6.87 GB). `--version` →
  `1.2.0-dev (build 13721, commit 9835ebd03)`.
- Trial-deployed `ggml-dec26` to **both** servers
  (`llama-server` + `llama-server-mini`); both health 200.
- Tested `ggml-dec26` on the P100 (primary): still trails `kmic-dec-05` on
  speed, so reverted **primary only** to `llama-server:kmic-dec-05`.
  Mini remains on `llama-server:ggml-dec26`.
- Compose backup: `compose-backup/docker-compose-2026-12-26-pre-ggml-212659.yml`
  (primary `kmic-dec-05`, mini `ggml-dec17`). Rollback anchor:
  `llama-server:stable-2026-12-26` (= `ggml-dec17`).

---

## Update — 2026-12-17 (upstream ggml pull + rebuild `ggml-dec17` → mini)

- `source-ggml/` fast-forwarded `e43fe3ba5` (Dec 11, build 13190) → `7b6f97fc5`
  (Dec 17, build 13436), 246 upstream commits. `source-kmic-68/` unchanged at
  `4990369e6` (no new commits on `p100-optimizations` or `p100-moe`); primary
  stays `kmic-dec-05`.
- Built `CUDA_DOCKER_ARCH="60;61"`, target `server` →
  `llama-server:ggml-dec17` (6.87 GB). `--version` →
  `1.2.0-dev (build 13436, commit 7b6f97fc5)`.
- Notable in the 246: `fe1563f36` q4_0/q8_0 K/V direct in the FA tile kernel
  (previously `ggml-dec11` forced a full f16 KV conversion on every prefill on
  Pascal); `4e3b93a46` one-column `MUL_MAT_ID` store past expert rows fix;
  `d316259b1` share draft compute buffers with the target; `c67eecf64` erf
  GELU for DFlash; `b344b48b1` dflash + mrope sections; MoE-cache and server
  disk-cache work. No CLI flag breakage for the mini presets.
- Deployed **mini only**: `docker-compose.yml` mini image →
  `llama-server:ggml-dec17`, then
  `docker compose up -d --force-recreate llama-server-mini`. Primary
  untouched (`llm-server` still `kmic-dec-05`).
- Smoke test: loaded `gemma-4-E4B-it-qat-UD-Q4_K_XL-mtp.gguf`, completion OK
  (` Paris.`, MTP draft 1/4 accepted), unloaded; GPUs back to idle.
- `script/build-ggml.sh` fixed: `--deploy` previously replaced **both**
  services' `image:` lines (unscoped `sed`) and recreated `llama-server`; now
  it rewrites only the `llama-server-mini:` image line, recreates only
  `llama-server-mini`, checks port 8081 health, and anchors rollback tags to
  the mini's current image.
- Compose backups: `compose-backup/docker-compose-2026-12-17-pre-ggml-225239.yml`,
  `compose-backup/docker-compose-2026-12-17-pre-ggml-231113.yml`.
  Rollback anchor: `llama-server:stable-2026-12-17` (= `kmic-dec-05`);
  mini rollback image `llama-server:ggml-dec11` retained.

---

## Update — 2026-11-16 (upstream ggml pull + build `ggml-nov16` → mini)

- Cloned `ggml-org/llama.cpp` into `source-ggml/` (git-ignored) at `master`
  `1d2e880ba` (build 12436). Chose `master` over the unmerged `pascal/*`
  contributor branches: our GPUs are covered (CUDA CMake lists `60` = P100
  FP16 intrinsics, `61` = Pascal `__dp4a`) and master carries recent sm_60
  work, e.g. `1623d8ce4 cuda: always use MMVQ for MUL_MAT_ID on sm_60`.
- Added `script/build-ggml.sh`; built with `CUDA_DOCKER_ARCH="60;61"`,
  target `server` → `llama-server:ggml-nov16` (6.82 GB).
- Verified `--version` → `1.0.0-dev (build 12436, commit 1d2e880ba)`.
  The same image ran on both the P100 (sm_60) and GTX 1060 (sm_61).
- Upstream CLI differences vs the forks: `--spec-draft-n-ubatch` (not
  `--spec-draft-ubatch-size`), and `--tools all` on a non-loopback bind now
  requires `--api-key` or `--allow-unauthenticated-tools`. The mini compose
  command adds the latter for the trusted LAN.
- A/B via `script/bench-image-ab.sh` (median of 2–3 runs, `/completion`
  timings, `cache_prompt=false`, identical prompts/args):

  | GPU | Model / ctx | Image | Prompt t/s | Decode t/s |
  |---|---|---|---|---|
  | P100 | Swift-1.5-27B / 64k, MTP | `kmic-nov9` | 211.6 | 32.2 |
  | P100 | Swift-1.5-27B / 64k, MTP | `ggml-nov16` | 137.7 | 18.3 |
  | P100 | gemma-4-12B / 32k, MTP | `kmic-nov9` | 538.8 | 70.6 |
  | P100 | gemma-4-12B / 32k, MTP | `ggml-nov16` | 531.1 | 49.9 |
  | 1060 | gemma-4-E4B / 131k, MTP | `thetom-nov8` (turbo4/2) | 516.7 | 86.2 |
  | 1060 | gemma-4-E4B / 131k, MTP | `ggml-nov16` (q4_0) | **886.7** | **87.4** |
  | 1060 | gemma-4-E4B / 16k, MTP | `thetom-nov8` (turbo4/2) | 561.9 | 88.7 |
  | 1060 | gemma-4-E4B / 16k, MTP | `ggml-nov16` (q4_0) | **947.1** | 86.4 |
  | 1060 | gemma-4-E4B / 16k, no spec | `thetom-nov8` (q4_0) | 560.2 | 30.3 |
  | 1060 | gemma-4-E4B / 16k, no spec | `ggml-nov16` (q4_0) | **940.8** | 28.4 |

  → Upstream loses to Kmic on the P100 (~1.5–1.8x decode on 27B, ~1.4x
  decode on 12B; prefill is close on 12B and ~1.5x slower on 27B). On the
  1060 it wins prefill (~1.7x) and, at the production 131k context, edge
  decode (+1.4%); at 16k decode is ~3% slower.
- Deployed **mini only**: `docker-compose.yml` mini image → `ggml-nov16`,
  `models/modelg.ini` KV → `q4_0`/`q4_0`. Primary stays `kmic-nov9`.
  Smoke test at 131k ctx: health 200, chat completion OK, 5,905 MiB used on
  the 6 GB card.
- Compose backups: `compose-backup/docker-compose-2026-11-16-pre-ggml-182518.yml`.
  Rollback anchor: `llama-server:stable-2026-11-16` (= `kmic-nov9`).
  Images `kmic-nov9`, `ggml-nov16`, `thetom-nov8` all retained.

---

## Update — 2026-11-09 (Kmic-68 pull + rebuild → `kmic-nov9`)

- Pulled `source-kmic-68`: `83a7f0839` → `bbad6fcfb` (324 commits ahead, 2026-10-24..11-06).
- Local uncommitted `src/llama-context.cpp` fused-GDN `qwen35moe` guard preserved (not committed); `<algorithm>` include already upstream — `script/build-kmic.sh` skipped it and re-applied only the GDN guard, forcing `--no-cache`.
- Notable upstream: OPTLOG 329 / upstream merge `ca89968a2` (gates, math attribution, speed); cuda GDN decode fusion (#18); sm_60 MoE expert GEMM work (q6_K experts, fp16 prompt processing, 128-row tiles); llama.cpp 0.9.0 / ggml 0.29.0; new models (Kimi-K3.1-Pro, LiquidAI LFM3 family, DSV4.1 flash, Metis-1.6, Clover, Ripple); server/UI/quantization/CI fixes.
- Built with `CUDA_DOCKER_ARCH=60` (sm_60 only), image `llama-server:kmic-nov9`.
- Verified `--version` → `0.9.0-dev (build 12662, commit bbad6fcfb)`.
- Deployed primary only (`docker compose up -d --force-recreate llama-server`); both services healthy (`/health` → 200). Mini stayed on `thetom-nov8`.
- Backup: `compose-backup/docker-compose-2026-11-09-pre-kmic-192929.yml`.
- Rollback anchor: `llama-server:stable-2026-11-09`.

---

## Update — 2026-10-29 (pull + build `thetom-oct29`)

- Pulled `source-thetom`: `ca28b4bc0` → `643956891` (12 commits, 88 files).
- New: **turbo5/turbo6 KV cache types** (CUDA + HIP FA, SET_ROWS, CPY), **Spark 2.5** arch.
- Local uncommitted fix in `src/models/lfm2.cpp` (`res->t_layer_inp[il] = cur;`) preserved.
- Build: `CUDA_DOCKER_ARCH="60;61"`, image `llama-server:thetom-oct29` (7.12 GB).
- Verified `llama-server --version` → `10878 (643956891)`.
- Smoke test both GPUs (E4B Q4_K_XL, ctx 2048, turbo4/turbo2): health 200 in ~3 s,
  chat completion OK, 1060 used ~2.7 GiB.
- `docker-compose.yml` updated to `thetom-oct29` for both services.

```bash
# Exact build command (from source-thetom/)
docker build --build-arg CUDA_DOCKER_ARCH="60;61" \
  -f .devops/cuda.Dockerfile --target server -t llama-server:thetom-oct29 .
```

---

## Update — 2026-10-31 (Kmic-68 P100 fork → primary)

- Added `source-kmic-68/` (`Kmic-68/llama.cpp`, branch `p100-optimizations`,
  HEAD `7461904db`, upstream `d327bf1f0` from 2026-10-24).
- P100/sm_60-tuned CUDA kernels. **Build with `CUDA_DOCKER_ARCH=60` only**:
  adding `61` silently disables the tuning (`__CUDA_ARCH_LIST__ == 600`).
- No TurboQuant in this fork; `turbo*` cache types are invalid. `models.ini`
  switched to `q4_0`/`q4_0`; added `spec-draft-ngl`, `spec-draft-ubatch-size`,
  `spec-draft-type-k/v` to the MTP/dflash presets.
- Compile fix: `src/llama-context.cpp` uses `std::max<int64_t>({...})`; GCC 14
  no longer pulls `<algorithm>` in transitively. `script/build-kmic.sh` applies
  this one-line include patch automatically.
- Build (from `source-kmic-68/`), or just `./script/build-kmic.sh --deploy`:

  ```bash
  docker build --build-arg CUDA_DOCKER_ARCH=60 \
    -f .devops/cuda.Dockerfile --target server \
    -t llama-server:kmic-p100-2026-10-31 .
  ```

- Verified `--version` → `0.7.0-dev (build 12323, commit 7461904db)`.
- Smoke: gemma-4-E4B Q4_K_XL, ctx 4096, q4_0/q4_0 → health 200 in ~6 s.
- Swift-1.5-27B @ 64k on P100: 13.68 GiB; 4,016-token prompt →
  **214.5 t/s prompt, 31.0 t/s decode**, 14,121 MiB peak.
- A/B vs TheTom (`thetom-oct29`, turbo4/turbo2), same prompt/GPU:

  | Build | KV | Prompt t/s | Decode t/s | Peak MiB |
  |---|---|---|---|---|
  | Kmic `7461904db` | q4_0/q4_0 | 214.5 | 31.0 | 14,121 |
  | TheTom `643956891` | turbo4/turbo2 | 102.4 | 19.4 | 14,385 |

  → ~2.1x prefill, ~1.6x decode.
- Deployed primary only (`docker compose up -d --force-recreate llama-server`);
  mini stayed on `thetom-oct29`. Both healthy; router mode; GPUs idle after tests.
- Backups: `compose-backup/docker-compose-2026-10-31-pre-kmic.yml`,
  `models/models.ini.thetom-2026-10-31.bak`, rollback tag
  `llama-server:stable-2026-10-31`.
- The 1060 can run the sm_60 image via minor-version binary compatibility, but
  it would execute P100 paths; keep the mini on TheTom.

---

## Update — 2026-10-31 (Kmic fused-GDN fix → `kmic-p100-2026-10-31-gdnfix`)

- `agents-a1-IQ4_XS-MTP-graft-headQ6.gguf` (arch `qwen35moe`, 256 experts,
  SSM/Gated Delta Net, 19 GiB) crashed on the first Kmic image during the
  warmup decode: `CUDA error: an illegal memory access` in
  `ggml_cuda_op_gated_delta_net_fused_cache`.
- Cause: the P100 fork forces `cparams.fused_gdn_ar/ch = true` and sets
  `auto_fgdn = false`, so the resolver never disables the fused GDN. The
  fused-cache kernel is not valid on sm_60 for this model.
- Fix in `source-kmic-68/src/llama-context.cpp`: disable fused GDN only for
  `LLM_ARCH_QWEN35MOE`; `qwen35` (e.g. Qwen3.5-9B) and other arches keep the
  tuned path. `script/build-kmic.sh` applies this guard automatically.
- Rebuilt as `llama-server:kmic-p100-2026-10-31-gdnfix` (same commit
  `7461904db`, build 12323). Old Kmic image remains as
  `llama-server:kmic-p100-2026-10-31` for rollback.

  ```bash
  ./script/build-kmic.sh --tag llama-server:kmic-p100-2026-10-31-gdnfix --yes
  ```
- Verified on the P100: model loads with `-ngl -1 --fit on`, ctx 30208,
  mmproj, and MTP; peak VRAM ~15.3 GiB; 16-token reply in ~250 ms decode;
  MTP draft acceptance 1.00 (10/10, mean len 3.0).
- Qwen3.5-9B (dense `qwen35`) still loads and runs with fused GDN enabled.
- Pre-fix compose backup: `compose-backup/docker-compose-2026-10-31-pre-kmic-125951.yml`.

---

## Update — 2026-11-06 (Kmic-68 pull + rebuild → `kmic-p100-nov6`)

- Pulled `source-kmic-68`: `7461904db` → `83a7f0839` (15 commits ahead, 20 files changed).
- Stashed local `src/llama-context.cpp` patches (`<algorithm>` include + fused-GDN `qwen35moe` guard); `<algorithm>` include was merged upstream (commit `be61e350a`) — redundant now; fused-GDN guard still local-only and re-applied by `script/build-kmic.sh`.
- Notable upstream changes: MTP stop-rule chat tables (`edffc3fa2`, +6.6% t/s at T 0.3), MTP stop-rule tables for thinking-on (`715e36256`, +2.9%), MTP draft stop rule from traced acceptance (`2700dfda8`, +4.7%), GDN state gather skip fix for Qwen3.6-35B-A3B decode crash (`72a97be54`), sm_60 IQ2/IQ3 sign flip + grid fixes (`00b52988c`), various MMQ/MoE/fattn CUDA optimizations.
- Built with `CUDA_DOCKER_ARCH=60` (sm_60 only), image `llama-server:kmic-p100-nov6`.
- Verified `--version` → `0.7.0-dev (build 12338, commit 83a7f0839)`.
- Deployed primary only (`docker compose up -d --force-recreate llama-server`); both services healthy (`/health` → 200). Mini stayed on `thetom-oct29`.
- Backup: `compose-backup/docker-compose-2026-11-06-pre-kmic-131603.yml`.
- Rollback anchor: `llama-server:stable-2026-11-06`.

---

## Update — 2026-11-08 (TheTom rebuild `thetom-nov8`)

- Pulled `source-thetom`: already up to date at `643956891` (no new commits on `feature/turboquant-kv-cache`).
- Built `llama-server:thetom-nov8` (7.12 GB) with `CUDA_DOCKER_ARCH="60;61"` and `--no-cache` via `script/build-thetom.sh --tag llama-server:thetom-nov8 --no-cache --yes`.
- Local uncommitted `src/models/lfm2.cpp` patch (`res->t_layer_inp[il] = cur;`) built in — fixes `GGML_ASSERT t_layer_inp null` crash for LFM2 + DSpark/DFlash draft sidecar.
- TURBO symbol `nm -D` check returned empty (symbols statically linked in the binary, not exported from `.so`); smoke test confirms turbo4/turbo2 KV functional.
- Deployed to `llama-server-mini` only; P100 primary stays on `kmic-p100-nov6`.
- Smoke test: `gemma-4-E4B-it-qat-UD-Q4_K_XL.gguf` on port 8081, health 200, chat completion OK (MTP draft: 12 drafted, 3 accepted; ~159 t/s prompt, ~37 t/s decode).
- Compose backup: `compose-backup/docker-compose-2026-11-08-pre-build.yml`.
- Rollback anchor: `llama-server:stable-2026-10-31` (`thetom-oct29`) still valid.

---

## Current Config

Both servers run router mode with `--models-preset`, `--flash-attn on`,
`--load-mode mlock`, `-np 1`, `--models-max 1`, `--tools all`.
The mini (upstream ggml) also passes `--allow-unauthenticated-tools` because
upstream refuses `--tools all` on a non-loopback bind without an API key.
Model-level flags live in the INI files, not `command:`.

Primary (`models.ini`, Kmic) `[*]` defaults:

```ini
c = 65536
n-gpu-layers = -1
ubatch-size = 2048
cache-type-k = q4_0
cache-type-v = q4_0
device = CUDA0
split-mode = none
main-gpu = 0
```

Secondary (`modelg.ini`, ggml) uses the same `q4_0`/`q4_0` KV; no
`device`/`split-mode`. The TheTom rollback uses `cache-type-k = turbo4`,
`cache-type-v = turbo2`.

- No preset currently splits across GPUs. To split, override
  `device = CUDA0,CUDA1` + `split-mode = layer` + `tensor-split` in that preset.
- 27B split on the 1060 (~4.8 GiB) conflicts with mini E4B (~5.5 GiB): keep mini idle.
- Kmic and ggml KV: `q4_0`, `q8_0`, `f16` (no turbo). TheTom rollback KV:
  `turbo6/5/4/3/2` (best compression), `q4_0`…`f16` also available.

---

## Hard-Won Rules

1. **CLI beats INI.** Only the `[*]` section is overridable per preset; put
   server-wide defaults in `[*]`, never `--device`/`--split-mode` in `command:`.
2. **Every INI section needs `model = /models/...`.** The section name is not
   mapped to `--model`; without it the child hangs "loading" forever.
3. **Router mode:** `--cache-type-k/v` and `--flash-attn` must stay in INI.
   Passing them on the compose command line crashes the parent.
4. **`ubatch-size` 2048 is current**, but 2048 + large ctx OOM'd the P100 before;
   drop to 512 if you see OOM.
5. **Use `--load-mode mlock`**, not deprecated `--no-mmap` + `--mlock`.
6. **Docker build cache trap:** `COPY` keeps timestamps; `touch` edited files
   or use `--no-cache` after manual source edits.
7. **Never lose TURBO code in merges (TheTom only).** After any merge verify:
   `type_traits[]` TURBO entries, `ggml_turbo_wht()`, `"TURBO_WHT"` in
   `GGML_OP_NAME[]`, CPU dispatch + `ops.cpp` impl, and brace balance in
   `ggml/src/ggml-cuda/fattn.cu`. Missing traits = SIGSEGV on model load.
8. **Check `GGML_OP_COUNT` / `RPC_PROTO_PATCH_VERSION`** after merges that add ops.
9. **Verify arch:** `docker run --rm --entrypoint /app/llama-server IMG --version`.
   The Kmic image is sm_60-only; ggml and TheTom are `60;61`.
10. **Kmic build arch is `60` only.** `CUDA_DOCKER_ARCH="60;61"` compiles but
    silently disables the P100 tuning (`__CUDA_ARCH_LIST__ == 600`).
11. **Kmic and upstream ggml have no TurboQuant.** Use `q4_0`/`q8_0`/`f16`;
    `turbo*` throws. Only TheTom supports `turbo*`.
12. **`<algorithm>` patch:** `source-kmic-68/src/llama-context.cpp` needs the
    include on GCC 14. `script/build-kmic.sh` adds it and forces `--no-cache`.
13. **Qwen3.5-MoE + fused GDN on sm_60:** the fused-cache kernel faults
    (`ggml_cuda_op_gated_delta_net_fused_cache`). `script/build-kmic.sh`
    disables fused GDN for `LLM_ARCH_QWEN35MOE` only. Do not remove that guard
    without testing `agents-a1-IQ4_XS-MTP-graft-headQ6.gguf`.
14. **Upstream ggml tools security gate:** `--tools all` on a non-loopback
    bind requires `--api-key` or `--allow-unauthenticated-tools`; otherwise
    the server exits during setup. The mini passes the latter for the LAN.
15. **Upstream draft-ubatch flag is `--spec-draft-n-ubatch`**, not the forks'
    `--spec-draft-ubatch-size`.

---

## Update Protocol (condensed)

0. **Decide which build:** Kmic (`source-kmic-68/`, primary/P100), upstream
   ggml (`source-ggml/`, mini/Pascal), or TheTom (`source-thetom/`, rollback).
   Does it fix a problem you have? Is the diff small in `ggml-alloc.c`,
   `ggml-cuda/`, `llama-kv-cache.cpp`, `arg.cpp`, `server.cpp`? Has the fork
   re-anchored upstream? If not, skip.
1. **Backup:** tag the running image, copy compose to `compose-backup/`,
   record `git log -1 --oneline` to `.backup_head`.
2. **Fetch + diff** before merging; flag TURBO removals (TheTom) and OP_COUNT changes.
3. **Pull/merge** in the matching source dir; TheTom: server files → theirs,
   TQ core → ours.
4. **Audit symbols/braces** (see rule 7, TheTom).
5. **Build** with the correct arch: Kmic `CUDA_DOCKER_ARCH=60`; ggml and
   TheTom `"60;61"` (add `--no-cache` after merges). Prefer
   `script/build-kmic.sh` / `script/build-ggml.sh` / `script/build-thetom.sh`.
6. **Smoke test** at small ctx, then the tightest model at full ctx.
7. **Deploy only the affected service:** update its `image:` and
   `docker compose up -d --force-recreate <service>`, check `/health`, then
   `nvidia-smi`.
8. **Rollback:** restore compose backup and restart; anchors are
   `stable-2026-10-31` (TheTom) and the pre-Kmic compose backup.

```bash
# Primary (Kmic) rollback to TheTom
cp compose-backup/docker-compose-2026-10-31-pre-kmic.yml docker-compose.yml
docker compose up -d --force-recreate llama-server
# anchor: llama-server:stable-2026-10-31 (= thetom-oct29)

# Generic rollback
docker tag llama-server:stable-YYYY-MM-DD llama-server:latest
cp compose-backup/docker-compose-YYYY-MM-DD-pre-update.yml docker-compose.yml
docker compose up -d --force-recreate llama-server llama-server-mini
```

---

## History (brief)

| Date | Event |
|---|---|
| 2026-12-26 | Mini → upstream ggml `9835ebd03` (`ggml-dec26`, build 13721, 60;61), 285 commits; Pascal MMQ/MMVQ CUDA refactors, server/router/KV fixes; trial on primary confirms it still trails Kmic on P100, primary reverted to `kmic-dec-05`; mini stays `ggml-dec26` |
| 2026-12-17 | Mini → upstream ggml `7b6f97fc5` (`ggml-dec17`, build 13436, 60;61), 246 commits; q4_0/q8_0 direct in FA tile kernel, MUL_MAT_ID decode fix, dflash erf GELU; primary stays `kmic-dec-05`; `build-ggml.sh --deploy` fixed to touch mini only |
| 2026-11-16 | Mini → upstream ggml `1d2e880ba` (`ggml-nov16`, 60;61), `modelg.ini` → q4_0; beats TheTom ~1.7x prefill at 131k; primary stays `kmic-nov9` |
| 2026-08-15 | Consolidated to `llama-server:thetom-aug14`; deleted older images |
| 2026-08-05 | Promoted TheTom fork: +1.9% avg; per-preset multi-GPU split |
| 2026-07-26 | July 26 merge caused P100 VRAM regression → rolled back to July 6 |
| 2026-07-06 | Merged upstream fully (0 behind); fixed `fattn.cu` brace bug, ubatch 2048→512 |
| 2026-10-18 | `thetom-oct18` from `ca28b4bc0` |
| 2026-10-29 | `thetom-oct29` from `643956891` (turbo5/6, Spark 2.5) |
| 2026-10-31 | Primary → Kmic-68 `7461904db` (`kmic-p100-2026-10-31`), q4_0 KV; ~2.1x prefill / ~1.6x decode vs TheTom on Swift-27B @ 64k |
| 2026-10-31 | Kmic fused-GDN guard → `kmic-p100-2026-10-31-gdnfix`; qwen35moe agents-a1 now runs on P100 |
| 2026-11-06 | Primary → Kmic-68 `83a7f0839` (`kmic-p100-nov6`); 15 upstream commits ahead of `7461904db`, MTP stop-rule tables +3–7% t/s, GDN crash fix, sm_60 IQ2/IQ3 grids; `<algorithm>` include merged upstream (fused-GDN guard still local-only) |
| 2026-11-09 | Primary → Kmic-68 `bbad6fcfb` (`kmic-nov9`); 324 upstream commits ahead of `83a7f0839`, OPTLOG 329 / upstream merge ca89968a2, GDN decode fusion, sm_60 MoE expert GEMM, llama.cpp 0.9.0 |
| 2026-11-08 | `thetom-nov8` from `643956891` (lfm2.cpp DSpark `t_layer_inp` patch; arch 60;61; mini deployed) |
