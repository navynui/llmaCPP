# llmaCPP — Local LLM Control Center

A personal Docker-based stack for managing local LLM inference, a web-based manager, and image generation on a single **NVIDIA GeForce RTX 3060 12 GB** (sm_86).

## Architecture

The system consists of three main components:

| Component | Role | Details |
|---|---|---|
| **`llama-server`** (Primary) | Core LLM Server | Betelgeuse llama.cpp inference backend on GPU 0 (RTX 3060 12 GB), Port `8080`. Router mode via `models.ini`. |
| **`llm-mobile`** | Web Control Panel | UI for server control, chat, benchmarking, model management, and ComfyUI gateway (Port `8000`). Also drives the **Strata** server (Port `8090`). |
| **`comfyUI`** | Image Generation | Third-party container for single/batch image generation (Port `8188`). |
| **Strata** (`strata`) | Third inference endpoint | Qwen4-35B-A3B GSQ-RCO models on the RTX 3060, Port `8090`. Deployed from `~/dev/strata`, not part of this stack — `llm-mobile` only reaches it over the published port. |

The Tesla P100 16 GB and GTX 1060 6 GB were removed on 2026-12-30. The RTX 3060 12 GB is now the only GPU; the `llama-server-mini` service (port 8081) was removed from `docker-compose.yml`.

The Strata row in the UI (Port `8090`) is container **`strata`**, image
`strata:0.2.44-qwen4-pascal-gsqmtp`, serving the Qwen4-35B-A3B GSQ-RCO models (147,456 context)
with the `strata-q4-lite` engine. The panel steers it by container name, and identifies a Strata
server by **port 8090**, so nothing above the name changed. See `AGENTS.md` §7b.

The primary runs the **Betelgeuse fork** (`llama-server:betelgeuse-dec30`, source in `source-betelgeuse/`),
built for sm_86 / CUDA 13.3 with MTP, DFlash, BasinKV, Glimmer support, and router mode. See
`AGENTS.md` for build details and `Dockerfile.betelgeuse` / `script/build-betelgeuse.sh`.

## Key Features

- **Single-GPU LLM Inference**: One `llama-server` router on the RTX 3060 serving the presets in `models/models.ini`.
- **Third Endpoint — Strata**: The panel also starts/stops/restarts and chats with the Strata server on port 8090 (container `strata`).
- **Per-Server Model Management**: `models/models.ini` presets with load/unload/reload via the web UI.
- **Chat Server Selector**: Choose which server to chat with from the Chat tab.
- **Single-GPU Telemetry**: Temperature, utilization, and VRAM metrics via MQTT.
- **Model Orchestration**: Seamlessly switch models via Router Mode.
- **Intelligent Benchmarking**: Integrated Benchmark module to track model TPS and qualitative scores via SQLite.
- **Image Pipeline**: Integrated ComfyUI interface with batch generation and local gallery management.

## Repository Layout

- `docker-compose.yml`: Primary configuration for all containers (`llama-server`, `llm-mobile`, `comfyui`).
- `Dockerfile.betelgeuse`: Multi-stage build for the Betelgeuse server image (sm_86 / CUDA 13.3).
- `models/`: GGUF model weights (git-ignored).
- `models/models.ini`: Model preset config for the primary router.
- `source-betelgeuse/`: Betelgeuse fork build source plus pinned `basinkv/` (git-ignored) — primary image.
- `source-kmic-68/`, `source-ggml/`, `source-thetom/`: retired Pascal-era fork sources (git-ignored, historical only).
- `script/`: `build-betelgeuse.sh`, legacy build scripts, `bench-image-ab.sh`, and `update-models.sh` — syncs the served model lists into the OpenCode / Pi / Hermes agent configs (Strata included; see `AGENTS.md` §7c).
- `docs/mtp-ab-procedure.md`: Reversible MTP weight-swap + A/B benchmark procedure (harness at `benchmark_results/mtp-ab/bench_ab.py`).
- `compose-backup/`: Archived and experimental configurations.

## Quick Start

### Deploy
```bash
docker compose up -d llama-server
```

### Manage
Access the **llm-mobile** UI at `http://localhost:8000` to control the LLM server and interface with ComfyUI.

### Build the image
```bash
./script/build-betelgeuse.sh --tag llama-server:betelgeuse-dec30 --deploy
```
The script builds `source-betelgeuse/` for sm_86 with `Dockerfile.betelgeuse` and requires the pinned
BasinKV checkout at `source-betelgeuse/basinkv` (`b57cbb9e32d259c71356d2ab4ae47db08f2a8854`).

## Configuration Note

- Primary server runtime parameters are in the `command:` section of the `llama-server` service in `docker-compose.yml`. Model presets are in `models/models.ini`.
- Server supports **Router Mode** via the INI file.
- Shared defaults belong in the INI `[*]` section, not the compose `command:` — per-model presets then override them (CLI command args beat INI values).
- Only one NVIDIA GPU exists (`device_ids: ['0']`); presets run single-GPU with GPU/CPU expert placement.

## Model INI File (`models/models.ini`)

Used by `llama-server` on GPU 0 (RTX 3060 12 GB). Current presets use `q4_0` KV.
```ini
[ModelName.gguf]
model = /models/ModelName.gguf
n-gpu-layers = -1
ctx-size = 4096
```
