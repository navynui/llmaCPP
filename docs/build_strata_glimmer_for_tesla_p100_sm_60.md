# Building `strata-glimmer` for Tesla P100 (`sm_60`)

> **Historical (2026-12-27).** The Tesla P100 was retired on 2026-12-30; the host now has a
> single RTX 3060 12 GB (sm_86). This guide is kept for reference only.

This guide walks through building a standalone `strata-glimmer` binary with `sm_60` (Pascal / Tesla P100) support using a CUDA 12.9 Docker container, smoke-testing it on GPU 0, and wiring it into your `~/dev/strata` Docker Compose stack.

> **Note:** Because CUDA 13 dropped Pascal support, you must use CUDA 12.x (`nvidia/cuda:12.9.1-devel-ubuntu22.04`). The glimmer `.cuh` kernels contain pre-`sm_61` fallback guards, so compilation is feasible, though running `strata-glimmer` on `sm_60` is **unvalidated** upstream.

---

## Step 1: Build `strata-glimmer` Standalone for `sm_60` in Docker

Bypass the top-level `engine/CMakeLists.txt` (which blocks `< sm_80`) by pointing CMake directly at `engine/src/glimmer`. Run this from your host:

```bash
mkdir -p ~/dev/strata/custom-glimmer-sm60

docker run --rm \
  -v /home/nui/dev/strata/Strata:/src:ro \
  -v /home/nui/dev/strata/custom-glimmer-sm60:/out \
  nvidia/cuda:12.9.1-devel-ubuntu22.04 \
  bash -c '
    set -euo pipefail
    apt-get update && apt-get install -y --no-install-recommends cmake ninja-build g++
    cmake -S /src/engine/src/glimmer -B /tmp/build -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_CUDA_ARCHITECTURES=60 \
      -DSTRATA_EXPERIMENTAL_SM60=ON
    cmake --build /tmp/build -j$(nproc)
    cp /tmp/build/strata-glimmer /out/
  '
```

*(Fallback: If `engine/src/glimmer/CMakeLists.txt` complains about missing parent-level variables or include paths, patch `CUDA_ARCHS["cuda12"]` in `tools/packaging/glimmer/build.py` to include `60` and run `python3 tools/packaging/glimmer/build.py --variant cuda12` inside the same container.)*

---

## Step 2: Verify `sm_60` Is Compiled Into the Binary

Confirm that the resulting binary contains an `sm_60` cubin/PTX image before testing on hardware:

```bash
cuobjdump --list-elf ~/dev/strata/custom-glimmer-sm60/strata-glimmer 2>/dev/null || \
  strings ~/dev/strata/custom-glimmer-sm60/strata-glimmer | grep -m5 "sm_60"
```

---

## Step 3: Smoke-Test Directly on the Tesla P100 (GPU 0)

Before modifying your Docker Compose stack, test the newly built binary directly on GPU 0 using the existing container's CUDA 12 runtime directory in `LD_LIBRARY_PATH`:

```bash
docker run --rm --gpus '"device=0"' \
  -v /home/nui/llmaCPP/models:/models:ro \
  -v /home/nui/dev/strata/custom-glimmer-sm60:/custom:ro \
  --entrypoint sh strata:0.2.44-qwen4-pascal-gsqmtp -c '
    LIB_DIR=/opt/strata/components/shapes/glimmer/engine/0.1.94-linux-x86_64-cuda-cuda12
    export LD_LIBRARY_PATH=/custom:$LIB_DIR
    /custom/strata-glimmer \
      --model /models/Muse-Glimmer-1.5-30B-GSQ-RCO-IQ3_XXS.gguf \
      --ctx 4096 --parallel 1 --kv auto --cpu-ffn auto \
      --ids 200000 --max-tokens 16 --temp 1.0'
```

### What to look for
* **Success:** You see `[glimmer] ready: arch=pascal ...` followed by generated tokens and **no** `FAIL glimmer_gemv_q8_1` error.
* **VRAM tuning:** `Muse-Glimmer-1.5-30B-GSQ-RCO-IQ3_XXS` is ~11.76 GiB, so on a 16 GB P100 you can test removing `--cpu-ffn auto` (or lowering `--ctx`) once the smoke test passes to see if it fits completely in HBM2.

---

## Step 4: Wire the Custom Binary into `~/dev/strata/docker-compose.yml`

If Step 3 succeeds, mount `/home/nui/dev/strata/custom-glimmer-sm60` into your `strata` service and update its environment variables:

```yaml
services:
  strata:
    volumes:
      # ... existing volumes ...
      - /home/nui/dev/strata/custom-glimmer-sm60:/opt/custom-glimmer:ro
    environment:
      # ... existing env ...
      GLIMMER_EXE: "/opt/custom-glimmer/strata-glimmer"
      GLIMMER_LIB_DIRS: "/opt/strata/components/shapes/glimmer/engine/0.1.94-linux-x86_64-cuda-cuda12"
      GLIMMER_GPU: "0"
      GLIMMER_CPU_FFN: "auto" # or empty "" once you test full VRAM fit
      GLIMMER_KV: "auto"
      GLIMMER_CONTEXT: "147456"
```

Restore the P100 preflight guard in `gsq/entrypoint.sh`:
* `min_free_vram_mib: 15000`
* `STRATA_PREFLIGHT_GPU=0`

Then recreate the stack and verify loading through the router:

```bash
cd ~/dev/strata && docker compose config -q && docker compose up -d --force-recreate strata

curl -s -X POST http://127.0.0.1:8090/v1/load \
  -H 'Content-Type: application/json' \
  -d '{"model":"muse-glimmer-1.5-30b-gsq-rco-iq3_xxs"}' | jq .
```

Check the engine log if needed:
* `/data/install/strata-muse-glimmer-1.5-30b-gsq-rco-iq3_xxs.log` (inside the container)