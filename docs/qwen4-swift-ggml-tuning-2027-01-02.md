# Qwen4 / Swift-Qwen4 GGUF tuning on `llama-server:ggml-jan02` — 2027-01-02

> Hardware: single **RTX 3060 12 GB** (sm_86), 31 GiB RAM, 8-core i7-9700K.
> Runtime: upstream ggml-org llama.cpp build `b13897-1642219b9` (commit `1642219b9`, 2027-01-02),
> image `llama-server:ggml-jan02`, router mode via `models/models.ini`.
> Models: Swift-Qwen4-35B-A3B GSQ-RCO IQ3_XXS (15.5 GB fused model + 11.5 GB PLE shard) and
> Qwen4-35B-A3B GSQ-RCO IQ3_XXS (same weights split, plus `mmproj-Qwen4-35B-A3B-BF16.gguf`).

## Research summary

Sources are listed at the bottom. The consensus for Swift-Qwen4 on llama.cpp:

- **Sampling** (model card): `temp = 1.0`, `top_p = 0.95`, `top_k = 20`, `min_p = 0.0`,
  `presence_penalty = 0`, **`repeat_penalty = 1.0`**.
- **Reasoning effort**: Swift was trained and benchmarked at `xhigh`; the Qwen4 chat template
  defaults to `high` and accepts `low`, `high`, `xhigh`, `off`. At `low` Swift scored slightly
  below base Qwen4 on GPQA; at `xhigh` it edged base out. Use `xhigh` for quality, `high` as a
  latency compromise, `low` only for speed.
- **MoE expert cache**: the main speed lever on 12 GB. Keep `moe-cache-mib` as large as VRAM
  allows; 1024 MiB leaves a lot of speed on the table. `--moe-cache-cpu-share` did **not** help
  on this 8-core host.
- **MTP**: community ranges from `spec-draft-n-max = 1` (RTX 3060, smaller quant) to 2–4.
  On this model+GPU `n-max = 2` is the balanced winner.
- **KV cache**: `q4_0` K/V is required to keep the 147,456-token context plus 2048 MiB expert
  cache inside 12 GB. `q8_0` K OOM'd during long prefill at this context/cache size.
- **Vision projector**: keep `mmproj` on the CPU (`no-mmproj-offload = 1`); GPU-offloading the
  861 MiB projector does not fit next to the 2048 MiB expert cache.
- **Context / offload**: `c = 147456`, `ncmoe = 25`, `ot = per_layer_token_embd=CPU`,
  `ubatch-size = 512`, `lazy-mode = off` stay as before. Larger `ubatch` (1024) boosts long
  prefill but costs list/structured decode; keep 512 unless prefill-heavy use dominates.

## Engine A/B — Swift-Qwen4 preset

`benchmark_results/ggml-vs-betelgeuse/` (5 measured runs, 2 warmups, medians):

| Metric | `betelgeuse-dec30` | `ggml-jan02` untuned | `ggml-jan02` tuned |
|---|---:|---:|---:|
| Prefill short (tok/s) | 480.9 | 436.5 | 477.4 |
| Prefill long 5.7k (tok/s) | 1226.9 | 906.7 | 964.0 |
| Decode prose 256 (tok/s) | 48.4 | 55.7 | 93.4\* |
| Decode list 512 (tok/s) | 81.7 | 91.5 | 116.0 |

\* `ggml-jan02-tuned.json` was captured with `reasoning_effort = high`: the benchmark's 256-token
"prose" completion was consumed by thinking tokens, so its 93.4 tok/s is a reasoning-stream
throughput, not visible prose. With the same low-effort stream, the engine-only tuning
(`moe-cache-mib = 2048`) improved decode from **55.7 → 65.1** prose and **91.5 → 95.4** list.
Engine settings were not changed by the later switch to `xhigh`.

## Tuning sweep (3 runs, 1 warm)

| Variant | Prefill short | Prefill long | Decode prose | Decode list | Verdict |
|---|---:|---:|---:|---:|---|
| A: `moe-cache 2048`, `ubatch 1024` | 473.7 | **1358.8** | 65.2 | 86.8 | Prefill gain, decode loss |
| B: `moe-cache 2048`, `ubatch 512` | 481.9 | 974.4 | 65.1 | 95.4 | **Kept** |
| C: B + MTP `n-max = 1` | 430.6 | 975.7 | 63.8 | 84.5 | Slower |
| D: B + MTP `n-max = 3` | 455.2 | 972.7 | 61.6 | 101.7 | List gain, prose loss |
| F: B + `moe-cache-cpu-share = 0.9` | 462.0 | 967.9 | 60.7 | 89.3 | Slower |
| B + `ctk = q8_0` | — | HTTP 500 on long prefill | — | — | OOM (~537 MiB free) |

## Final preset settings

`models/models.ini` is git-ignored (local config); the committed record is this document.
Both `[Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.gguf]` and
`[Swift-Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.gguf]` now share:

```ini
ngl = 99
load-mode = none
lazy-mode = off
ot = per_layer_token_embd=CPU
ncmoe = 25
moe-cache-mib = 2048
c = 147456
ctk = q4_0
ctv = q4_0
ubatch-size = 512
spec-type = draft-mtp
spec-draft-n-max = 2
spec-draft-p-min = 0.0
jinja = 1
temp = 1.0
top-p = 0.95
top-k = 20
min-p = 0.0
repeat-penalty = 1.0
reasoning-preserve = 1
reasoning = 1
chat-template-kwargs = {"reasoning_effort": "xhigh"}
```

Differences kept model-specific:

- **Swift**: `model = /models/Swift-Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS.gguf` plus
  `ple = /models/Qwen4-35B-A3B-UD-IQ4_XS-00002-of-00002.gguf`; no `mmproj`.
- **Qwen4**: `model = /models/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf` (split shard
  auto-loaded), `mmproj = /models/mmproj-Qwen4-35B-A3B-BF16.gguf`, and
  **`no-mmproj-offload = 1`**. Without the last flag Qwen4 OOMs on load:
  `allocating 860.98 MiB on device 0: cudaMalloc failed: out of memory`.

Global changes:

- `[*]` now carries `repeat-penalty = 1.1` (previous server default).
- `docker-compose.yml` no longer passes `--repeat-penalty 1.1` on the CLI, because CLI values
  override INI presets and previously prevented Swift/Qwen4 from using `1.0`. Other presets
  still inherit `1.1` from `[*]`.
- `[*]` keeps `fit = 1`, `load-mode = mlock`, etc.; Qwen4 presets override as before.

## Validation and current state

- `llama-server:ggml-jan02` container healthy on `:8080`.
- Qwen4 base loaded successfully with `moe-cache-mib = 2048` + `no-mmproj-offload = 1`
  (~11.2 GiB VRAM, load ~24 s), then unloaded to leave the previously loaded model active.
- Swift-Qwen4 loaded and left running (~11.2–11.5 GiB / 12.2 GiB VRAM; ~0.8–1.0 GiB headroom).
- Strata on `:8090` healthy and idle-unloaded.
- Results and sweep logs: `benchmark_results/ggml-vs-betelgeuse/`
  (`betelgeuse-dec30.json`, `ggml-jan02.json`, `ggml-jan02-tuned.json`, `tuning/`).
- Backups: `compose-backup/docker-compose-2027-01-02-125751-pre-swift-tuning.yml`,
  `models.ini` pre-tuning copy at `/tmp/opencode/models.ini.pre-swift-tuning.bak` (ephemeral).

## Sources

- Model card / quant table: https://huggingface.co/ukisai/Swift-Qwen4-35B-A3B-GGUF
- HF community configs (RTX 3090, CPU mmproj, `repeat-penalty 1.0`, `reasoning high`):
  https://huggingface.co/ukisai/Swift-Qwen4-35B-A3B-GGUF/discussions/3
- Jeena, Qwen4 on RTX 3060 12 GB (expert cache, `no-mmproj-offload`, KV split):
  https://jeena.net/qwen4-35b-a3b
- HN llama.cpp configs (MTP `n-max 2`, `per_layer_token_embd=CPU`, q8 KV, `--cpu-moe` cache):
  https://news.ycombinator.com/item?id=50958726 and https://news.ycombinator.com/item?id=50975543
- JetBrains, Qwen4 on 12 GB GPUs (expert cache / quant / KV notes):
  https://blog.jetbrains.com/junie/2026/12/qwen4-35b-junie-local/
