#!/usr/bin/env bash
# build-ggml.sh — build the upstream ggml-org/llama.cpp server image (source-ggml)
# Pascal target: P100 (sm_60) + GTX 1060 (sm_61).
#
# Usage:
#   ./script/build-ggml.sh [--tag TAG] [--no-cache] [--deploy] [--yes]
# Examples:
#   ./script/build-ggml.sh
#   ./script/build-ggml.sh --tag llama-server:ggml-dec17 --yes
#   ./script/build-ggml.sh --tag llama-server:ggml-dec17 --deploy

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/source-ggml"
COMPOSE="$ROOT/docker-compose.yml"
ARCH="60;61"
DEFAULT_TAG="llama-server:ggml-$(date +%Y%m%d)"
TAG="$DEFAULT_TAG"
NOCACHE=""
DEPLOY=0
YES=0

RED='\033[0;31m'; GRN='\033[0;32m'; YEL='\033[0;33m'; NC='\033[0m'
log()  { echo -e "${GRN}[build-ggml]${NC} $*"; }
warn() { echo -e "${YEL}[build-ggml] WARN:${NC} $*"; }
die()  { echo -e "${RED}[build-ggml] FAIL:${NC} $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null || die "missing: $1"; }

usage(){
  cat <<EOF
Usage: $(basename "$0") [options]
  --tag TAG     image tag (default: $DEFAULT_TAG)
  --no-cache    docker build --no-cache
  --deploy      recreate the secondary (llama-server-mini) after a successful build
  --yes         skip confirmation prompt
  -h/--help     this help
Source: $SRC (upstream master)
Arch:   CUDA_DOCKER_ARCH=$ARCH (P100=60, 1060=61)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag) TAG="$2"; shift 2;;
    --no-cache) NOCACHE="--no-cache"; shift;;
    --deploy) DEPLOY=1; shift;;
    --yes) YES=1; shift;;
    -h|--help) usage; exit 0;;
    *) die "unknown arg: $1 (see --help)";;
  esac
done

need docker; need git; need python3
[[ -d "$SRC" ]] || die "source dir not found: $SRC"
[[ -f "$SRC/.devops/cuda.Dockerfile" ]] || die "cuda.Dockerfile not found in $SRC"
[[ -f "$COMPOSE" ]] || die "docker-compose.yml not found"

DATE="$(date +%Y-%m-%d)"
STABLE_TAG="llama-server:stable-$DATE"
log "backup current mini image and compose"
if docker image inspect "$STABLE_TAG" >/dev/null 2>&1; then
  warn "$STABLE_TAG already exists, keeping it"
else
  current="$(docker inspect -f '{{.Config.Image}}' llm-server-mini 2>/dev/null || true)"
  if [[ -n "$current" ]] && docker image inspect "$current" >/dev/null 2>&1; then
    docker tag "$current" "$STABLE_TAG"
    log "  tagged $current -> $STABLE_TAG"
  else
    warn "  could not determine the running mini image; no rollback tag made"
  fi
fi
mkdir -p "$ROOT/compose-backup"
BACKUP="$ROOT/compose-backup/docker-compose-$DATE-pre-ggml-$(date +%H%M%S).yml"
cp "$COMPOSE" "$BACKUP"
log "  compose backup: ${BACKUP#$ROOT/}"
git -C "$SRC" log -1 --oneline
git -C "$SRC" status --porcelain | head -20

if [[ $YES -eq 0 ]]; then
  echo -e "${YEL}Build $TAG from $SRC @ $(git -C "$SRC" log -1 --oneline) ? [y/N]${NC}"
  read -r ans; [[ "$ans" == y || "$ans" == Y ]] || { log "aborted"; exit 0; }
fi

log "docker build $TAG (CUDA_DOCKER_ARCH=$ARCH) ${NOCACHE:+(no-cache)}"
cd "$SRC"
docker build \
  $NOCACHE \
  --build-arg CUDA_DOCKER_ARCH="$ARCH" \
  -f .devops/cuda.Dockerfile \
  --target server \
  -t "$TAG" .

log "built: $TAG  $(docker images --format '{{.Size}}' "$TAG" 2>/dev/null | head -1)"
log "verify:"
docker run --rm --entrypoint /app/llama-server "$TAG" --version || true

if [[ $DEPLOY -eq 1 ]]; then
  log "deploying secondary only -> $TAG"
  # Rewrite only the image: line inside the `llama-server-mini:` service block.
  python3 - "$COMPOSE" "$TAG" <<'PY'
import re, sys
path, tag = sys.argv[1], sys.argv[2]
lines = open(path).readlines()
in_mini, changed = False, []
for i, line in enumerate(lines):
    if re.match(r'^  llama-server-mini:\s*(#.*)?$', line):
        in_mini = True
        continue
    if in_mini and re.match(r'^  \S', line):
        in_mini = False
    if in_mini and re.match(r'^\s+image:\s*llama-server:', line):
        indent = re.match(r'^(\s+)image:', line).group(1)
        lines[i] = f"{indent}image: {tag}\n"
        changed.append(i + 1)
if len(changed) != 1:
    sys.exit(f"expected exactly one image line under llama-server-mini, found {len(changed)}")
open(path, "w").writelines(lines)
print(f"  {path}:{changed[0]} -> {tag}")
PY
  ( cd "$ROOT" && docker compose -f "$COMPOSE" up -d --force-recreate llama-server-mini )
  h=""
  for _ in $(seq 1 60); do
    h="$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8081/health 2>/dev/null || true)"
    [[ "$h" == "200" ]] && break
    sleep 1
  done
  echo "  mini health:    ${h:-000}"
  echo "  primary health: $(curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/health 2>/dev/null || true)"
  nvidia-smi --query-gpu=index,name,memory.used,memory.total --format=csv,noheader 2>/dev/null || true
fi

log "Done. Image: $TAG"
