#!/usr/bin/env bash
set -euo pipefail

# update-models.sh — Sync the local agent configs with the running model servers
#
# Endpoints (OpenAI-compatible /v1/models):
#   llama-cpp1: http://localhost:8080   Primary / Tesla P100      (no auth)
#   llama-cpp2: http://localhost:8081   Secondary / GTX 1060      (no auth)
#   strata:     http://localhost:8090   Strata / P100             (keyless; optional key supported)
#
# Writes (each backed up to <file>.bak first):
#   ~/.config/opencode/opencode.jsonc   provider."llama-cpp1" / "llama-cpp2" / "strata"
#   ~/.pi/agent/models.json             providers."llama-cpp1" / "llama-cpp2" / "strata"
#   ~/.hermes/config.yaml               providers."LocalA" / "LocalB" / "Strata"
#
# The Hermes file is edited surgically: only the `providers:` block is rewritten, so every other
# setting, comment and the formatting in that 700-line file survive (a YAML round-trip would not
# keep its comments). Everything else in it is left byte-for-byte alone.

OPENCODE_CONFIG="${HOME}/.config/opencode/opencode.jsonc"
PI_CONFIG="${HOME}/.pi/agent/models.json"
HERMES_CONFIG="${HERMES_CONFIG:-${HOME}/.hermes/config.yaml}"
STRATA_KEY_FILE="${STRATA_KEY_FILE:-${HOME}/dev/strata/Strata-data/state/api-key}"

HOST="127.0.0.1"
PORT1="8080"
PORT2="8081"
PORT3="8090"
STRATA_KEY="${STRATA_API_KEY:-}"          # empty: read from STRATA_KEY_FILE at run time
DRY_RUN=0

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Sync available models from the model servers to:
  - ${OPENCODE_CONFIG}
  - ${PI_CONFIG}
  - ${HERMES_CONFIG}

Options:
  --dry-run              Show discovered models and planned updates without modifying files
  --host <ip>            Server host (default: 127.0.0.1)
  --port1 <port>         Primary (llama-server) port (default: 8080)
  --port2 <port>         Secondary (llama-server) port (default: 8081)
  --port3 <port>         Strata port (default: 8090)
  --strata-key <key>     Optional Strata API key (only sent when the server requires auth)
  --strata-key-file <p>  Optional key file fallback (default: ${HOME}/dev/strata/Strata-data/state/api-key)
  --hermes-config <p>    Hermes config path (default: ${HOME}/.hermes/config.yaml)
  -h, --help             Show this help message
EOF
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --host)
            HOST="$2"
            shift 2
            ;;
        --port1)
            PORT1="$2"
            shift 2
            ;;
        --port2)
            PORT2="$2"
            shift 2
            ;;
        --port3)
            PORT3="$2"
            shift 2
            ;;
        --strata-key)
            STRATA_KEY="$2"
            shift 2
            ;;
        --strata-key-file)
            STRATA_KEY_FILE="$2"
            shift 2
            ;;
        --hermes-config)
            HERMES_CONFIG="$2"
            shift 2
            ;;
        -h|--help)
            usage
            ;;
        *)
            echo "Unknown argument: $1" >&2
            usage
            ;;
    esac
done

python3 - "$HOST" "$PORT1" "$PORT2" "$PORT3" "$DRY_RUN" \
        "$OPENCODE_CONFIG" "$PI_CONFIG" "$HERMES_CONFIG" \
        "$STRATA_KEY" "$STRATA_KEY_FILE" << 'EOF'
import sys, os, urllib.request, json, re, copy, shutil

host = sys.argv[1]
port1 = sys.argv[2]
port2 = sys.argv[3]
port3 = sys.argv[4]
dry_run = sys.argv[5] == "1"
opencode_path = os.path.expanduser(sys.argv[6])
pi_path = os.path.expanduser(sys.argv[7])
hermes_path = os.path.expanduser(sys.argv[8])
strata_key = sys.argv[9] or ""
strata_key_file = sys.argv[10]

url1 = f"http://{host}:{port1}/v1/models"
url2 = f"http://{host}:{port2}/v1/models"
url3 = f"http://{host}:{port3}/v1/models"

def load_strata_key():
    """Optional Strata key: --strata-key / $STRATA_API_KEY, else the legacy key file.

    Strata is keyless by default, so this is only used when the server rejects a keyless
    request with 401/403. "none" (the upstream no-key sentinel) means no key.
    """
    if strata_key:
        return "" if strata_key.strip().lower() == "none" else strata_key
    for p in (strata_key_file, os.path.expanduser(strata_key_file)):
        try:
            with open(p, encoding="utf-8") as f:
                k = f.read().strip()
                if k:
                    return "" if k.lower() == "none" else k
        except OSError:
            continue
    return ""

def strip_jsonc_comments(text):
    def replacer(match):
        s = match.group(0)
        if s.startswith('/'):
            return ''
        return s
    pattern = re.compile(
        r'//.*?$|/\*.*?\*/|"(?:\\.|[^\\"])*"',
        re.DOTALL | re.MULTILINE
    )
    stripped = re.sub(pattern, replacer, text)
    stripped = re.sub(r',\s*([\]}])', r'\1', stripped)
    return stripped

def fetch_endpoint(url, api_key="", quiet=False):
    headers = {'User-Agent': 'update-models/1.0'}
    if api_key:
        headers['Authorization'] = f"Bearer {api_key}"
    try:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=5) as resp:
            data = json.load(resp)
            models = data.get("data", [])
            # Strata lists alias ids separately (alias_of the canonical model); they are not
            # extra models, so drop them to keep one entry per real model.
            return [m for m in models if not m.get("alias_of")]
    except urllib.error.HTTPError as e:
        if not quiet and e.code in (401, 403):
            print(f"[!] {url}: rejected ({e.code}) - check the API key", file=sys.stderr)
        return None
    except Exception:
        return None

def extract_ctx_size(m):
    args = m.get("status", {}).get("args", [])
    if "--ctx-size" in args:
        idx = args.index("--ctx-size")
        if idx + 1 < len(args):
            try:
                return int(args[idx + 1])
            except ValueError:
                pass
    if "-c" in args:
        idx = args.index("-c")
        if idx + 1 < len(args):
            try:
                return int(args[idx + 1])
            except ValueError:
                pass
    preset = m.get("status", {}).get("preset", "")
    for line in preset.splitlines():
        line = line.strip()
        if line.startswith("ctx-size =") or line.startswith("c ="):
            try:
                return int(line.split("=")[1].strip())
            except ValueError:
                pass
    # Strata (and any OpenAI-shaped server) has no args/preset: prefer the advertised limit,
    # then the widest context it will accept, then the plain field. `context_length` alone is the
    # context the model happens to be loaded with, which is not the ceiling the agents need.
    limit = m.get("limit", {}) or {}
    for key in ("context",):
        if isinstance(limit.get(key), (int, float)) and limit[key] > 0:
            return int(limit[key])
    for key in ("max_context_length", "max_model_len", "context_length"):
        if isinstance(m.get(key), (int, float)) and m[key] > 0:
            return int(m[key])
    return 65536


def extract_output_limit(m, ctx=None):
    limit = m.get("limit", {}) or {}
    out = limit.get("output")
    if isinstance(out, (int, float)) and out > 0:
        return min(int(out), int(ctx) if ctx else int(out))
    return 8192

def is_vision_model(m):
    args = m.get("status", {}).get("args", [])
    if "--mmproj" in args:
        return True
    input_mods = m.get("architecture", {}).get("input_modalities", [])
    if "image" in input_mods:
        return True
    preset = m.get("status", {}).get("preset", "")
    for line in preset.splitlines():
        line = line.strip()
        if line.startswith("mmproj ="):
            return True
    return False

def has_reasoning(m):
    args = m.get("status", {}).get("args", [])
    arg_str = " ".join(args)
    if "preserve_thinking" in arg_str or "reasoning_effort" in arg_str or "enable_thinking" in arg_str:
        return True
    preset = m.get("status", {}).get("preset", "")
    if "preserve_thinking" in preset or "reasoning_effort" in preset or "enable_thinking" in preset:
        return True
    return False

def generate_friendly_name(filename):
    KNOWN_NAMES = {
        "NVIDIA-Nemotron-Labs-3-Elastic-12B-A2B.i1-Q5_K_M.gguf": "Nemotron 3 Elastic 12B-A2B (Q5_K_M)",
        "Nemotron-3.5-Bolt-E4B-DFlash-BF16.gguf": "Nemotron 3.5 Bolt E4B DFlash (BF16)",
        "Swift-1.5-Qwen3.8-27B-GSQ-RCO-IQ3_S-mtp.gguf": "Swift 1.5 Qwen3.8 27B MTP (IQ3_S)",
        "Qwen3.8-27B-UD3.1-Q3_K_XL.gguf": "Qwen3.8 27B (UD3.1 Q3_K_XL)",
        "gemma-4-12B-it-qat-UD-Q4_K_XL.gguf": "Gemma 4 12B IT (UD Q4_K_XL)",
        "gemma-4-E4B-it-qat-UD-Q4_K_XL.gguf": "Gemma 4 E4B IT (UD Q4_K_XL)",
        "gemma-4-E4B-it-qat-UD-Q4_K_XL-mtp.gguf": "Gemma 4 E4B IT MTP (UD Q4_K_XL)",
        "gemma-4-E4B-it-dspark.gguf": "Gemma 4 E4B IT DSpark",
        "Qwen3.8-27B-DFlash2-Q4_K_M.gguf": "Qwen3.8 27B DFlash2 (Q4_K_M)",
        "Qwen3.8-27B-GSQ-RCO-IQ3_XXS-mtp.gguf": "Qwen3.8 27B GSQ-RCO MTP (IQ3_XXS)",
        "Whittle-Next-27B-A3B.Q4_K_S.gguf": "Whittle Next 27B-A3B (Q4_K_S)",
        "swift-qwen4-35b-a3b-gsq-rco-iq3_xxs": "Swift Qwen4 35B-A3B GSQ-RCO (IQ3_XXS)",
        "qwen4-35b-a3b-gsq-rco-iq3_xxs": "Qwen4 35B-A3B GSQ-RCO (IQ3_XXS)",
    }
    if filename in KNOWN_NAMES:
        return KNOWN_NAMES[filename]

    clean = filename
    if clean.endswith(".gguf"):
        clean = clean[:-5]
    if clean.startswith("NVIDIA-"):
        clean = clean[7:]
    
    is_mtp = False
    if clean.endswith("-mtp"):
        is_mtp = True
        clean = clean[:-4]
    
    quant_match = re.search(r'[\.\-](?:i[0-9]\-)?((?:IQ|Q)[0-9]_[A-Za-z0-9_]+|BF16|F16|F32)$', clean)
    quant = ""
    if quant_match:
        quant = quant_match.group(1)
        clean = clean[:quant_match.start()]
    
    ud_match = re.search(r'[\.\-](UD[0-9\.]*)$', clean, re.IGNORECASE)
    ud_str = ""
    if ud_match:
        ud_str = ud_match.group(1).upper()
        clean = clean[:ud_match.start()]

    clean = re.sub(r'[\.\-]qat', '', clean, flags=re.IGNORECASE)
    
    parts = clean.replace('_', ' ').replace('-', ' ').split()
    title_parts = []
    for p in parts:
        if p.lower() == 'it':
            title_parts.append('IT')
        elif p.lower().startswith('dflash'):
            title_parts.append('DFlash' + p[6:])
        elif p.lower() == 'dspark':
            title_parts.append('DSpark')
        elif p.isupper():
            title_parts.append(p)
        elif any(c.isupper() for c in p[1:]):
            title_parts.append(p)
        else:
            title_parts.append(p.capitalize())
    
    base = " ".join(title_parts)
    if is_mtp:
        base += " MTP"
    
    q_parts = []
    if ud_str:
        q_parts.append(ud_str)
    if quant:
        q_parts.append(quant)
    
    if q_parts:
        return f"{base} ({' '.join(q_parts)})"
    return base

print(f"Connecting to endpoints...")
m1 = fetch_endpoint(url1)
m2 = fetch_endpoint(url2)
# Strata is keyless by default: try without a key first and write "not-needed" into the agent
# configs when that works.  Only use/send the optional key when the server asks for one.  This
# keeps a missing or unreadable legacy key file from skipping the Strata sync altogether.
strata_key_candidate = load_strata_key()
strata_key_used = ""
m3 = fetch_endpoint(url3, quiet=True)
if m3 is None:
    if strata_key_candidate:
        m3 = fetch_endpoint(url3, strata_key_candidate)
        if m3 is not None:
            strata_key_used = strata_key_candidate
    else:
        # No key to try: re-probe with notices so a 401/403 is reported to the user.
        m3 = fetch_endpoint(url3)
strata_connected = m3 is not None
strata_config_key = strata_key_used or "not-needed"
if m1 is None and m2 is None and m3 is None:
    print(f"[ERROR] No endpoint answered ({url1}, {url2}, {url3})! Aborting.", file=sys.stderr)
    sys.exit(1)

if m1 is not None:
    print(f"[✓] Primary ({url1}): {len(m1)} models found")
    for m in m1:
        print(f"    - {m['id']} (ctx: {extract_ctx_size(m)}, tags: {m.get('tags', [])})")
else:
    print(f"[!] Primary ({url1}) unreachable, keeping existing config.")

if m2 is not None:
    print(f"[✓] Secondary ({url2}): {len(m2)} models found")
    for m in m2:
        print(f"    - {m['id']} (ctx: {extract_ctx_size(m)}, tags: {m.get('tags', [])})")
else:
    print(f"[!] Secondary ({url2}) unreachable, keeping existing config.")

if m3 is not None:
    print(f"[✓] Strata ({url3}): {len(m3)} models found")
    for m in m3:
        print(f"    - {m['id']} (ctx: {extract_ctx_size(m)}, tags: {m.get('tags', [])})")
else:
    print(f"[!] Strata ({url3}) unreachable or key rejected, keeping existing config.")

# Load OpenCode config
opencode_cfg = {}
if os.path.exists(opencode_path):
    with open(opencode_path, "r", encoding="utf-8") as f:
        try:
            opencode_cfg = json.loads(strip_jsonc_comments(f.read()))
        except Exception as e:
            print(f"[ERROR] Failed to parse {opencode_path}: {e}", file=sys.stderr)
            sys.exit(1)
else:
    print(f"[WARN] OpenCode config not found at {opencode_path}, will create new.", file=sys.stderr)
    opencode_cfg = {
        "$schema": "https://opencode.ai/config.json",
        "provider": {}
    }

# Load Hermes config (read as YAML to keep the old provider settings; written back as text)
hermes_text = ""
hermes_old = {}
if os.path.exists(hermes_path):
    with open(hermes_path, "r", encoding="utf-8") as f:
        hermes_text = f.read()
    try:
        import yaml
        doc = yaml.safe_load(hermes_text) or {}
        hers = doc.get("providers") or {}
        hermes_old = {k: (v if isinstance(v, dict) else {}) for k, v in hers.items()}
    except Exception as e:
        print(f"[WARN] Hermes config is not valid YAML ({e}); its provider blocks are rebuilt anyway.", file=sys.stderr)
else:
    print(f"[WARN] Hermes config not found at {hermes_path}, will create new.", file=sys.stderr)

# Load Pi config
pi_cfg = {}
if os.path.exists(pi_path):
    with open(pi_path, "r", encoding="utf-8") as f:
        try:
            pi_cfg = json.load(f)
        except Exception as e:
            print(f"[ERROR] Failed to parse {pi_path}: {e}", file=sys.stderr)
            sys.exit(1)
else:
    print(f"[WARN] Pi config not found at {pi_path}, will create new.", file=sys.stderr)
    pi_cfg = {"providers": {}}

# Update OpenCode
def update_opencode_provider(prov_key, models_list, default_port, strata=False):
    if "provider" not in opencode_cfg:
        opencode_cfg["provider"] = {}
    if prov_key not in opencode_cfg["provider"]:
        opts = {
            "baseURL": f"http://localhost:{default_port}/v1",
            "timeout": 600000,
        }
        # Strata is keyless by default; send a key only when the server required one.
        opts["apiKey"] = strata_config_key if strata else "not-needed"
        name = "Strata (:8090)" if strata else f"{prov_key} (:{default_port})"
        opencode_cfg["provider"][prov_key] = {
            "npm": "@ai-sdk/openai-compatible",
            "name": name,
            "options": opts,
            "models": {}
        }
    # A stale entry can carry anything (the hand-made Strata block had a dummy key and no
    # baseURL for this port), so the identity fields are rewritten on every run.
    prov = opencode_cfg["provider"][prov_key]
    prov.setdefault("options", {})
    prov["options"]["baseURL"] = f"http://localhost:{default_port}/v1"
    prov["options"]["apiKey"] = strata_config_key if strata else "not-needed"
    prov["options"].setdefault("timeout", 600000)
    old_models = opencode_cfg["provider"][prov_key].get("models", {})
    new_models = {}
    for m in models_list:
        mid = m["id"]
        ctx = extract_ctx_size(m)
        output_limit = extract_output_limit(m, ctx)
        is_vis = is_vision_model(m)
        reasoning = has_reasoning(m)
        
        entry = copy.deepcopy(old_models[mid]) if mid in old_models else {}
        entry["name"] = generate_friendly_name(mid)
        entry.setdefault("limit", {})["context"] = ctx
        entry["limit"]["output"] = output_limit
        
        if is_vis:
            entry["modalities"] = {"input": ["text", "image"], "output": ["text"]}
        elif "modalities" in entry:
            del entry["modalities"]
            
        # Strata's models are the reasoning kind (Qwen4 / Inkling) and its /models carries no
        # args to sniff, so the effort levels are published for them; a client can then ask for
        # off | low | high | xhigh, which the Qwen4 dialect accepts.
        if strata:
            entry["variants"] = {k: {"reasoningEffort": k} for k in ("off", "low", "high", "xhigh")}
        elif reasoning and "variants" not in entry:
            entry["variants"] = {"xhigh": {"reasoningEffort": "xhigh"}}
            
        new_models[mid] = entry
    opencode_cfg["provider"][prov_key]["models"] = new_models

if m1 is not None:
    update_opencode_provider("llama-cpp1", m1, port1)
if m2 is not None:
    update_opencode_provider("llama-cpp2", m2, port2)
if m3 is not None:
    update_opencode_provider("strata", m3, port3, strata=True)

# Verify default model in OpenCode
curr_model = opencode_cfg.get("model", "")
valid_models = []
for pkey in ["llama-cpp1", "llama-cpp2", "strata"]:
    if pkey in opencode_cfg.get("provider", {}):
        for mid in opencode_cfg["provider"][pkey].get("models", {}):
            valid_models.append(f"{pkey}/{mid}")
if curr_model not in valid_models and valid_models:
    opencode_cfg["model"] = valid_models[0]
    print(f"[!] Default OpenCode model reset to: {opencode_cfg['model']}")

# Update Pi agent
def update_pi_provider(prov_key, models_list, default_port, strata=False):
    if "providers" not in pi_cfg:
        pi_cfg["providers"] = {}
    if prov_key not in pi_cfg["providers"]:
        pi_cfg["providers"][prov_key] = {
            "baseUrl": f"http://localhost:{default_port}/v1",
            "api": "openai-completions",
            "apiKey": strata_config_key if strata else "not-needed",
            "models": []
        }
    # Keep the provider identity in sync on every run (base URL, keyless/key auth, compat).
    pi_prov = pi_cfg["providers"][prov_key]
    pi_prov["baseUrl"] = f"http://localhost:{default_port}/v1"
    pi_prov["api"] = "openai-completions"
    pi_prov["apiKey"] = strata_config_key if strata else "not-needed"
    if strata:
        pi_prov["compat"] = {"supportsDeveloperRole": False, "supportsReasoningEffort": True}
    old_models = {m["id"]: m for m in pi_prov.get("models", []) if "id" in m}
    new_list = []
    for m in models_list:
        mid = m["id"]
        ctx = extract_ctx_size(m)
        output_limit = extract_output_limit(m, ctx)
        is_vis = is_vision_model(m)
        tags = m.get("tags", [])
        
        if mid in old_models:
            entry = copy.deepcopy(old_models[mid])
            entry["contextWindow"] = ctx
            entry["maxTokens"] = output_limit
            entry["tags"] = tags
            entry["input"] = ["text", "image"] if is_vis else ["text"]
        else:
            entry = {
                "id": mid,
                "contextWindow": ctx,
                "input": ["text", "image"] if is_vis else ["text"],
                "tags": tags,
                "maxTokens": output_limit
            }
        # Strata is the reasoning kind: let Pi know so it shows the effort choice.
        if strata:
            entry["reasoning"] = True
        else:
            entry.pop("reasoning", None)
        new_list.append(entry)

    pi_cfg["providers"][prov_key]["models"] = new_list

if m1 is not None:
    update_pi_provider("llama-cpp1", m1, port1)
if m2 is not None:
    update_pi_provider("llama-cpp2", m2, port2)
if m3 is not None:
    update_pi_provider("strata", m3, port3, strata=True)

# ── Hermes ───────────────────────────────────────────────────────────────────────────
# Hermes' config is ~700 lines of unrelated settings, comments and hand-tuning, and Hermes
# rewrites this file itself, so it is edited as text rather than through a YAML dump: only the
# `providers:` block is rebuilt, and inside it only the three providers this script owns
# (LocalA, LocalB, Strata). A provider block that exists is replaced in place; one that does
# not is appended inside the section. Every other byte of the file is left untouched.

HERMES_PROVIDERS = (("LocalA", port1, "llama-cpp1", False),
                    ("LocalB", port2, "llama-cpp2", False),
                    ("Strata", port3, "strata", True))


_PLAIN_WORDS = {"true", "false", "null", "yes", "no", "on", "off", "~", ""}


def _y_scalar(v):
    """A YAML scalar in hermes' own style: bare when that is unambiguous, quoted otherwise."""
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return str(v)
    t = str(v)
    if t.lower() in _PLAIN_WORDS or re.match(r"^[-+]?[0-9]", t):
        return json.dumps(t, ensure_ascii=False)
    # `:` is allowed inside a plain scalar; `: ` (a mapping) and ` #` (a comment) are not.
    if (re.match(r"^[A-Za-z0-9_./:@+][A-Za-z0-9_./:@+ -]*$", t)
            and ": " not in t and " #" not in t and not t.endswith(":")):
        return t
    return json.dumps(t, ensure_ascii=False)


def _hermes_provider_yaml(prov_key, cfg, indent="  "):
    """One provider entry as YAML text (two-space indent, as hermes writes it)."""
    lines = [f"{indent}{prov_key}:"]
    pad = indent + "  "
    for k, v in cfg.items():
        if k == "models":
            lines.append(f"{pad}models:")
            for mid, extra in v.items():
                lines.append(f"{pad}  {_y_scalar(mid)}:")
                for ek, ev in extra.items():
                    lines.append(f"{pad}    {ek}: {_y_scalar(ev)}")
        else:
            lines.append(f"{pad}{k}: {_y_scalar(v)}")
    return lines


def _top_level_starts(text):
    return [(m.group(1), m.start()) for m in re.finditer(r"^([A-Za-z_][A-Za-z0-9_]*):", text, re.MULTILINE)]


def _block_span(lines, key, indent):
    """First/last line index of `key:` sitting at `indent` (its body is deeper-indented)."""
    prefix = " " * indent + key + ":"
    first = None
    for i, l in enumerate(lines):
        if l.startswith(prefix) and (len(l) == len(prefix) or l[len(prefix)] == " "):
            first = i
            break
    if first is None:
        return None
    last = first
    for j in range(first + 1, len(lines)):
        l = lines[j]
        if not l.strip():
            last = j
            continue
        if (len(l) - len(l.lstrip(" "))) <= indent:
            break
        last = j
    return first, last


def update_hermes(text, models_by_port):
    """Rebuild the LocalA / LocalB / Strata entries of `providers:`; return the new text."""
    span = None
    for key, st in _top_level_starts(text):
        if key == "providers":
            end = len(text)
            for _, st2 in _top_level_starts(text):
                if st2 > st:
                    end = st2
                    break
            span = (st, end)
            break
    def _entry_for(prov_key):
        _port = {k: p for k, p, _, _ in HERMES_PROVIDERS}[prov_key]
        _strata = {k: s_ for k, _, _, s_ in HERMES_PROVIDERS}[prov_key]
        return _hermes_entry(prov_key, models_by_port[_port], _strata, hermes_old.get(prov_key, {}))

    building = [l for k, _p, _kt, _s in HERMES_PROVIDERS for l in _hermes_provider_yaml(k, _entry_for(k))]

    if span is None:
        anchor = min((st for k, st in _top_level_starts(text)
                      if k in ("image_gen", "known_plugin_toolsets")), default=None)
        body = "providers:\n" + "\n".join(building) + "\n"
        if anchor is None:
            return text.rstrip("\n") + "\n\n" + body
        return text[:anchor] + body + "\n" + text[anchor:]

    start, end = span
    lines = text[start:end].split("\n")
    header, body_lines = lines[0], lines[1:]
    for prov_key, _port, _key_text, _strata in HERMES_PROVIDERS:
        sp = _block_span(body_lines, prov_key, 2)
        replacement = _hermes_provider_yaml(prov_key, _entry_for(prov_key))
        if sp is None:
            while body_lines and not body_lines[-1].strip():
                body_lines.pop()
            body_lines += [""] + replacement
        else:
            first, last = sp
            body_lines = body_lines[:first] + replacement + body_lines[last + 1:]
    trailing = "\n" if text[end - 1] == "\n" else ""
    return text[:start] + "\n".join([header, *body_lines]).rstrip("\n") + "\n" + trailing + text[end:]


def _hermes_entry(prov_key, models_list, strata=False, existing=None):
    """The provider entry hermes wants: api, key, the model ids, their context lengths."""
    ids = [m["id"] for m in models_list]
    models = {mid: {"context_length": extract_ctx_size(m)} for mid, m in zip(ids, models_list)}
    port = {k: p for k, p, _, _ in HERMES_PROVIDERS}[prov_key]
    old = existing or {}
    entry = {
        "api": f"http://localhost:{port}/v1",
        "api_key": "not-needed",
        "model": ids[0] if ids else "",
        "models": models,
        "models_discovered": True,
    }
    if strata:
        # Connected keyless -> "not-needed"; connected with auth -> the key. If Strata was
        # unreachable this run, keep the existing key instead of blanking it.
        entry["api_key"] = strata_config_key if strata_connected else (old.get("api_key") or "not-needed")
    # Keep each entry's shape: a key hermes did not have is not introduced - except the ones the
    # Strata entry already used, which are kept for it.
    if strata or "default_model" in old:
        # keep a default the user picked themselves, as long as that model is still served
        kept = old.get("default_model")
        entry["default_model"] = kept if kept in ids else (ids[0] if ids else "")
    if strata:
        # Qwen4's thinking level: the same `low` llmMobile and the compose default use.
        entry["reasoning_effort"] = "low"
    elif "reasoning_effort" in old:
        entry["reasoning_effort"] = old["reasoning_effort"]
    return entry


# ── Hermes ───────────────────────────────────────────────────────────────────────────
# The file is edited as text, not through a YAML dump: it is ~700 lines of unrelated settings
# and comments that a round-trip would destroy. Only the `providers:` block is touched, and
# inside it only the provider blocks this script owns (LocalA / LocalB / Strata): a block that
# is there is replaced in place, one that is not is appended at the end of the section.

# Build the new Hermes text (once the two llama-server lists and Strata's are known).
models_by_port = {port1: m1 or [], port2: m2 or [], port3: m3 or []}


def _hermes_models_as_list(old_models):
    """Hermes keeps models as {id: {context_length: n}}; turn it back into /v1/models shape."""
    if isinstance(old_models, dict):
        return [{"id": mid, "limit": {"context": int((v or {}).get("context_length") or 65536)}}
                for mid, v in old_models.items() if isinstance(mid, str)]
    if isinstance(old_models, list):
        return old_models
    return []


for prov_key, port in (("LocalA", port1), ("LocalB", port2), ("Strata", port3)):
    if models_by_port[port] == [] and hermes_old.get(prov_key, {}).get("models"):
        models_by_port[port] = _hermes_models_as_list(hermes_old[prov_key]["models"])
hermes_new = update_hermes(hermes_text, models_by_port) if hermes_text else update_hermes("", models_by_port)

if dry_run:
    print("\n--- [DRY RUN] OpenCode 'strata' provider ---")
    print(json.dumps(opencode_cfg.get("provider", {}).get("strata", {}), indent=2))
    print("\n--- [DRY RUN] Pi 'strata' provider ---")
    print(json.dumps(pi_cfg.get("providers", {}).get("strata", {}), indent=2))
    print("\n--- [DRY RUN] Hermes providers: block (everything else in the file is untouched) ---")
    sp = None
    for key, st in _top_level_starts(hermes_new):
        if key == "providers":
            end = len(hermes_new)
            for _, st2 in _top_level_starts(hermes_new):
                if st2 > st:
                    end = st2
                    break
            sp = (st, end)
            break
    print(hermes_new[sp[0]:sp[1]].rstrip("\n") if sp else "(no providers block)")
    print("\nDry-run complete. No files were modified.")
    sys.exit(0)

# Write OpenCode config with backup
os.makedirs(os.path.dirname(opencode_path), exist_ok=True)
if os.path.exists(opencode_path):
    bak_path = opencode_path + ".bak"
    shutil.copy2(opencode_path, bak_path)
    print(f"[✓] Backup created: {bak_path}")

with open(opencode_path, "w", encoding="utf-8") as f:
    json.dump(opencode_cfg, f, indent=2)
    f.write("\n")
print(f"[✓] Updated {opencode_path}")

# Write Pi config with backup
os.makedirs(os.path.dirname(pi_path), exist_ok=True)
if os.path.exists(pi_path):
    bak_path = pi_path + ".bak"
    shutil.copy2(pi_path, bak_path)
    print(f"[✓] Backup created: {bak_path}")

with open(pi_path, "w", encoding="utf-8") as f:
    json.dump(pi_cfg, f, indent=2)
    f.write("\n")
print(f"[✓] Updated {pi_path}")

# Write Hermes config (text surgery: only the providers block changed)
if hermes_new != hermes_text:
    os.makedirs(os.path.dirname(hermes_path), exist_ok=True)
    if os.path.exists(hermes_path):
        bak_path = hermes_path + ".bak"
        shutil.copy2(hermes_path, bak_path)
        print(f"[✓] Backup created: {bak_path}")
    with open(hermes_path, "w", encoding="utf-8") as f:
        f.write(hermes_new)
    print(f"[✓] Updated {hermes_path} (providers block only)")
else:
    print(f"[=] {hermes_path} already up to date")

print("Update completed successfully.")
EOF
