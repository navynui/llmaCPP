#!/usr/bin/env bash
# build-betelgeuse.sh — build the Betelgeuse server image (source-betelgeuse)
# Target: RTX 3060 12 GB (SM86), CUDA 13.3, router mode.
#
# Usage:
#   ./script/build-betelgeuse.sh [--tag TAG] [--no-cache] [--deploy] [--yes]
# Examples:
#   ./script/build-betelgeuse.sh
#   ./script/build-betelgeuse.sh --tag llama-server:betelgeuse-dec30 --yes
#   ./script/build-betelgeuse.sh --tag llama-server:betelgeuse-dec30 --deploy

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/source-betelgeuse"
COMPOSE="$ROOT/docker-compose.yml"
DOCKERFILE="$ROOT/Dockerfile.betelgeuse"
ARCH="86"
DEFAULT_TAG="llama-server:betelgeuse-$(date +%Y%m%d)"
TAG="$DEFAULT_TAG"
NOCACHE=""
DEPLOY=0
YES=0
BASINKV_COMMIT="b57cbb9e32d259c71356d2ab4ae47db08f2a8854"

RED='\033[0;31m'; GRN='\033[0;32m'; YEL='\033[0;33m'; NC='\033[0m'
log()  { echo -e "${GRN}[build-betelgeuse]${NC} $*"; }
warn() { echo -e "${YEL}[build-betelgeuse] WARN:${NC} $*"; }
die()  { echo -e "${RED}[build-betelgeuse] FAIL:${NC} $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null || die "missing: $1"; }

usage(){
  cat <<EOF
Usage: $(basename "$0") [options]
  --tag TAG     image tag (default: $DEFAULT_TAG)
  --no-cache    docker build --no-cache
  --deploy      recreate the primary (llama-server) after a successful build
  --yes         skip confirmation prompt
  -h|--help     this help
Source: $SRC (Betelgeuse main)
Arch:   CUDA_ARCH=$ARCH (RTX 3060, sm_86)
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
[[ -f "$DOCKERFILE" ]] || die "Dockerfile not found: $DOCKERFILE"
[[ -f "$COMPOSE" ]] || die "docker-compose.yml not found"
[[ -f "$SRC/basinkv/LICENSE" ]] || die "missing BasinKV checkout at $SRC/basinkv (commit $BASINKV_COMMIT)"
[[ "$(git -C "$SRC/basinkv" rev-parse HEAD 2>/dev/null || true)" == "$BASINKV_COMMIT" ]] || die "BasinKV must be checked out at $BASINKV_COMMIT"

DATE="$(date +%Y-%m-%d)"
STABLE_TAG="llama-server:stable-$DATE"
log "backup current primary image and compose"
if docker image inspect "$STABLE_TAG" >/dev/null 2>&1; then
  warn "$STABLE_TAG already exists, keeping it"
else
  current="$(docker inspect -f '{{.Config.Image}}' llm-server 2>/dev/null || true)"
  if [[ -n "$current" ]] && docker image inspect "$current" >/dev/null 2>&1; then
    docker tag "$current" "$STABLE_TAG"
    log "  tagged $current -> $STABLE_TAG"
  else
    warn "  could not determine the running primary image; no rollback tag made"
  fi
fi
mkdir -p "$ROOT/compose-backup"
BACKUP="$ROOT/compose-backup/docker-compose-$DATE-pre-betelgeuse-$(date +%H%M%S).yml"
cp "$COMPOSE" "$BACKUP"
log "  compose backup: ${BACKUP#$ROOT/}"
git -C "$SRC" log -1 --oneline
git -C "$SRC" status --porcelain | grep -v '^?? basinkv/' | head -20 || true

if [[ $YES -eq 0 ]]; then
  echo -e "${YEL}Build $TAG from $SRC @ $(git -C "$SRC" log -1 --oneline) ? [y/N]${NC}"
  read -r ans; [[ "$ans" == y || "$ans" == Y ]] || { log "aborted"; exit 0; }
fi

log "docker build $TAG (CUDA_ARCH=$ARCH) ${NOCACHE:+(no-cache)}"
docker build \
  $NOCACHE \
  --build-arg CUDA_ARCH="$ARCH" \
  --build-arg APP_REVISION="$(git -C "$SRC" rev-parse --short HEAD)" \
  -f "$DOCKERFILE" \
  --target runtime \
  -t "$TAG" "$SRC"

log "built: $TAG  $(docker images --format '{{.Size}}' "$TAG" 2>/dev/null | head -1)"
log "verify:"
docker run --rm --entrypoint /app/bel-server "$TAG" --version || true

if [[ $DEPLOY -eq 1 ]]; then
  log "deploying primary only -> $TAG"
  python3 - "$COMPOSE" "$TAG" <<'PY'
import re, sys
path, tag = sys.argv[1], sys.argv[2]
lines = open(path).readlines()
in_primary, changed = False, []
for i, line in enumerate(lines):
    if re.match(r'^  llama-server:\s*(#.*)?$', line):
        in_primary = True
        continue
    if in_primary and re.match(r'^  \S', line):
        in_primary = False
    if in_primary and re.match(r'^\s+image:\s*\S+', line):
        indent = re.match(r'^(\s+)image:', line).group(1)
        lines[i] = f"{indent}image: {tag}\n"
        changed.append(i + 1)
if len(changed) != 1:
    sys.exit(f"expected exactly one image line under llama-server, found {len(changed)}")
open(path, "w").writelines(lines)
print(f"  {path}:{changed[0]} -> {tag}")
PY
  ( cd "$ROOT" && docker compose up -d --force-recreate llama-server )
  h=""
  for _ in $(seq 1 60); do
    h="$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/health 2>/dev/null || true)"
    [[ "$h" == "200" ]] && break
    sleep 1
  done
  echo "  primary health: ${h:-000}"
  echo "  strata health:  $(curl -s -o /dev/null -w '%{http_code}' http://localhost:8090/health 2>/dev/null || true)"
  nvidia-smi --query-gpu=index,name,memory.used,memory.total --format=csv,noheader 2>/dev/null || true
fi

log "Done. Image: $TAG"
