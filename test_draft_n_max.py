#!/usr/bin/env python3
"""Test draft-n-max from 15 down to 1 by restarting llama-server and reloading via API."""
import json, re, subprocess, sys, time

INI = "/home/nui/llmaCPP/models/models.ini"
MODEL = "Muse-Glimmer-1.5-30B-UD-IQ3_XXS.gguf"

def set_draft_n_max(value: int):
    with open(INI) as f:
        content = f.read()
    pattern = r'(\[Muse-Glimmer-1\.5-30B-UD-IQ3_XXS\.gguf\].*?)(spec-draft-n-max\s*=\s*\d+)'
    m = re.search(pattern, content, re.DOTALL)
    if not m:
        print("ERROR: could not find spec-draft-n-max in last block")
        sys.exit(1)
    new_content = content[:m.start(2)] + f"spec-draft-n-max = {value}" + content[m.end(2):]
    with open(INI, "w") as f:
        f.write(new_content)

def restart_container():
    r = subprocess.run(
        ["docker", "compose", "restart", "llama-server"],
        capture_output=True, text=True, timeout=60
    )
    return r.returncode == 0

def wait_for_server(timeout=120):
    """Wait until the server responds to /v1/models."""
    start = time.time()
    while time.time() - start < timeout:
        r = subprocess.run(
            ["curl", "-s", "http://127.0.0.1:8080/v1/models"],
            capture_output=True, text=True, timeout=10
        )
        if r.returncode == 0 and r.stdout.strip():
            try:
                json.loads(r.stdout)
                return True
            except Exception:
                pass
        time.sleep(3)
    return False

def load_model():
    r = subprocess.run(
        ["curl", "-s", "-X", "POST", "http://127.0.0.1:8000/api/llm/models/load",
         "-H", "Content-Type: application/json",
         "-d", json.dumps({"model": MODEL})],
        capture_output=True, text=True, timeout=60
    )
    return r.returncode == 0

def wait_for_loaded(timeout=180):
    start = time.time()
    while time.time() - start < timeout:
        r = subprocess.run(
            ["curl", "-s", "http://127.0.0.1:8080/v1/models"],
            capture_output=True, text=True, timeout=10
        )
        try:
            data = json.loads(r.stdout)
            for m in data.get("data", []):
                if m.get("id") == MODEL and m.get("status", {}).get("value") == "loaded":
                    return True
        except Exception:
            pass
        time.sleep(3)
    return False

def get_draft_n_max_actual():
    r = subprocess.run(
        ["curl", "-s", "http://127.0.0.1:8080/v1/models"],
        capture_output=True, text=True, timeout=10
    )
    data = json.loads(r.stdout)
    for m in data.get("data", []):
        if m.get("id") == MODEL:
            args = m["status"]["args"]
            for i, a in enumerate(args):
                if a == "--spec-draft-n-max":
                    return int(args[i + 1])
    return None

def run_chat():
    payload = {
        "model": MODEL,
        "messages": [{"role": "user", "content": "Tell me a short story about a robot learning to paint. Keep it under 200 words."}],
        "max_tokens": 200,
        "temperature": 0.7,
    }
    r = subprocess.run(
        ["curl", "-s", "http://127.0.0.1:8080/v1/chat/completions",
         "-H", "Content-Type: application/json",
         "-d", json.dumps(payload)],
        capture_output=True, text=True, timeout=120
    )
    try:
        data = json.loads(r.stdout)
        timings = data.get("timings", {})
        return {
            "predicted_per_second": timings.get("predicted_per_second"),
            "predicted_n": timings.get("predicted_n"),
            "draft_n": timings.get("draft_n"),
            "draft_n_accepted": timings.get("draft_n_accepted"),
        }
    except Exception as e:
        print(f"  [chat] parse error: {e}")
        return None

results = []

for n in range(15, 0, -1):
    print(f"\n=== draft-n-max = {n} ===")
    set_draft_n_max(n)
    print(f"  [ini] set spec-draft-n-max = {n}")
    print(f"  [docker] restarting llama-server...")
    if not restart_container():
        print(f"  [ERROR] restart failed")
        continue
    if not wait_for_server():
        print(f"  [ERROR] server not responding")
        continue
    print(f"  [api] loading model...")
    if not load_model():
        print(f"  [ERROR] load failed")
        continue
    if not wait_for_loaded():
        print(f"  [ERROR] model did not load")
        continue
    actual = get_draft_n_max_actual()
    print(f"  [ready] loaded (actual spec-draft-n-max = {actual})")
    res = run_chat()
    if res:
        print(f"  [result] {res['predicted_per_second']:.2f} tok/s  "
              f"tokens={res['predicted_n']}  draft_n={res['draft_n']}  accepted={res['draft_n_accepted']}")
        results.append((n, res["predicted_per_second"]))
    else:
        print(f"  [ERROR] chat failed")

print("\n" + "=" * 55)
print("RESULTS SUMMARY (draft-n-max -> tokens/sec)")
print("=" * 55)
for n, tps in results:
    print(f"  n={n:2d}  ->  {tps:7.2f} tok/s")
print("=" * 55)
