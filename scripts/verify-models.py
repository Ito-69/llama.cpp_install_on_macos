#!/usr/bin/env python3
"""Checks catalog/models.json against Hugging Face.

Entries in "byMemory" name one file per Mac memory size; each is checked
instead of the ~4-bit file.

For every model: the repo exists and is public (not gated), it contains a
~4-bit GGUF (Q4_K_M preferred), and the listed sizeGB is within 20% of that
file's real size (split files are summed). Entries marked "mtp": true must
have MTP tensors in that file's header (first 16 MB, fetched with a Range
request). Prints a table; exits 1 on any failure. Uses only the standard
library. HF_TOKEN is optional.
"""
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

CATALOG = sys.argv[1] if len(sys.argv) > 1 else "catalog/models.json"
INSTALLER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "install-llama.sh")
PREFERRED = ["Q4_K_M", "UD-Q4_K_XL", "Q4_K_XL", "Q4_K", "MXFP4", "Q4_0", "Q4_K_S", "IQ4_XS", "Q4_1"]
TOLERANCE = 0.20
SPLIT = re.compile(r"-(\d{5})-of-(\d{5})\.gguf$")


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "llamamate-catalog-check"})
    token = os.environ.get("HF_TOKEN")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode()), r.headers


def header_has_mtp(repo, path):
    """True if the GGUF header (first 16 MB) names MTP (nextn) tensors."""
    url = f"https://huggingface.co/{repo}/resolve/main/{urllib.parse.quote(path)}"
    req = urllib.request.Request(url, headers={"User-Agent": "llamamate-catalog-check",
                                               "Range": "bytes=0-16777215"})
    token = os.environ.get("HF_TOKEN")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(req, timeout=120) as r:
        head = r.read(16 * 1024 * 1024)
    return b"nextn_predict_layers" in head and b".nextn." in head


def list_files(repo):
    files = []
    url = f"https://huggingface.co/api/models/{repo}/tree/main?recursive=true"
    while url:
        data, headers = get(url)
        for e in data:
            if e.get("type") == "file" and e.get("path", "").endswith(".gguf"):
                size = (e.get("lfs") or {}).get("size") or e.get("size") or 0
                files.append((e["path"], size))
        m = re.search(r'<([^>]+)>;\s*rel="next"', headers.get("Link", "") or "")
        url = m.group(1) if m else None
    return files


def is_helper(name):
    """Image projectors and separate draft models; same rule as the app."""
    name = name.lower()
    return "mmproj" in name or name.startswith(("mtp-", "dflash-"))


def set_size(files, first):
    """Size of the model whose first part is `first`, 0 if that file or a part is missing."""
    sizes = dict(files)
    m = SPLIT.search(first)
    if not m:
        return sizes.get(first, 0)
    parts = [f"{first[:m.start()]}-{i:05d}-of-{m.group(2)}.gguf" for i in range(1, int(m.group(2)) + 1)]
    return sum(sizes[p] for p in parts) if all(p in sizes for p in parts) else 0


def check_by_memory(entry):
    """Rows for one "byMemory" entry: (name, result, detail)."""
    repo = entry["id"]
    info, _ = get(f"https://huggingface.co/api/models/{repo}")
    if info.get("gated"):
        return [(repo, "FAIL", f"gated ({info.get('gated')}) - needs a login")]
    for key in ("name", "description"):
        if not entry.get(key):
            return [(repo, "FAIL", f"missing '{key}'")]
    if not entry.get("variants"):
        return [(repo, "FAIL", "no variants")]
    files = list_files(repo)
    rows = []
    for v in entry["variants"]:
        name = f"{repo}  [{v['minRAM']} GB Mac]"
        real = set_size(files, v["file"]) / 1e9
        if not real:
            rows.append((name, "FAIL", f"{v['file']} or one of its parts not found"))
        elif abs(v["sizeGB"] - real) / real > 0.02:
            rows.append((name, "FAIL", f"sizeGB {v['sizeGB']} but {v['file']} is {real:.1f} GB"))
        elif entry.get("mtp") and not header_has_mtp(repo, v["file"]):
            rows.append((name, "FAIL", f"marked mtp but {v['file']} has no MTP (nextn) tensors"))
        else:
            rows.append((name, "ok", f"{real:.1f} GB ({v['file']})"))
    return rows


def pick(files):
    """Best ~4-bit GGUF; split sets are grouped and summed."""
    groups = {}
    for path, size in files:
        name = path.split("/")[-1]
        if is_helper(name):
            continue
        key = SPLIT.sub("", path)
        g = groups.setdefault(key, [0, path])
        g[0] += size
    for quant in PREFERRED:
        for key, (size, first) in sorted(groups.items()):
            if quant.lower() in key.lower():
                return quant, first, size
    return None


def main():
    with open(CATALOG) as f:
        catalog = json.load(f)
    assert catalog.get("version") == 1, "unsupported catalog version"
    # The app prefers whichever copy (cached download or built-in) has the
    # higher revision, so it must be an integer and go up with every change.
    assert isinstance(catalog.get("revision"), int), "catalog needs an integer 'revision'"
    # "models" is the main shortlist; "community" holds opt-in fine-tunes
    # (separate key, so app versions without the opt-in never show them).
    models = [dict(m, _list="models") for m in catalog["models"]]
    models += [dict(m, _list="community") for m in catalog.get("community", [])]
    by_memory = catalog.get("byMemory", [])
    ids = [m["id"] for m in models + by_memory]
    failures = 0
    rows = []
    if len(ids) != len(set(ids)):
        print("FAIL duplicate ids in catalog")
        failures += 1
    for m in models:
        for key in ("id", "name", "sizeGB", "minRAM", "description"):
            if key not in m:
                rows.append((m.get("id", "?"), "FAIL", f"missing '{key}'"))
                failures += 1
        repo = m["id"] if m["_list"] == "models" else m["id"] + "  [community]"
        if "id" not in m:
            continue
        try:
            info, _ = get(f"https://huggingface.co/api/models/{m['id']}")
            if info.get("gated"):
                rows.append((repo, "FAIL", f"gated ({info.get('gated')}) - needs a login"))
                failures += 1
                continue
            files = list_files(m["id"])
            found = pick(files)
        except urllib.error.HTTPError as e:
            rows.append((repo, "FAIL", f"HTTP {e.code}"))
            failures += 1
            continue
        except Exception as e:  # network etc.
            rows.append((repo, "FAIL", str(e)))
            failures += 1
            continue
        if not found:
            names = ", ".join(sorted(p.split("/")[-1] for p, _ in files)[:12]) or "none"
            rows.append((repo, "FAIL", f"no ~4-bit GGUF file (found: {names})"))
            failures += 1
            continue
        quant, path, size = found
        real = size / 1e9
        listed = float(m["sizeGB"])
        if real <= 0 or abs(listed - real) / real > TOLERANCE:
            rows.append((repo, "FAIL", f"sizeGB {listed} but {quant} is {real:.1f} GB ({path})"))
            failures += 1
        elif m.get("mtp") and not header_has_mtp(m["id"], path):
            rows.append((repo, "FAIL", f"marked mtp but {path} has no MTP (nextn) tensors"))
            failures += 1
        else:
            note = " + MTP heads" if m.get("mtp") else ""
            rows.append((repo, "ok", f"{quant} {real:.1f} GB ({path}){note}"))

    for entry in by_memory:
        try:
            result = check_by_memory(entry)
        except Exception as e:
            result = [(entry.get("id", "?"), "FAIL", str(e) or repr(e))]
        rows += result
        failures += sum(r[1] == "FAIL" for r in result)

    # The installer's presets must point at files that exist.
    with open(INSTALLER) as f:
        presets = sorted(set(re.findall(r'MODEL_REPO="([^"$]+)"\s+MODEL_FILE="([^"$]+)"', f.read())))
    if not presets:
        rows.append((INSTALLER, "FAIL", "no presets found"))
        failures += 1
    for repo, name in presets:
        try:
            ok = name in [p for p, _ in list_files(repo)]
            detail = name if ok else f"{name} not found"
        except Exception as e:
            ok, detail = False, f"{name}: {e}"
        rows.append((repo + "  [installer]", "ok" if ok else "FAIL", detail))
        failures += 0 if ok else 1

    width = max(len(r[0]) for r in rows) if rows else 10
    lines = [f"{s:4}  {repo:{width}}  {detail}" for repo, s, detail in rows]
    print("\n".join(lines))
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a") as f:
            f.write("| Model | Result | Detail |\n|---|---|---|\n")
            for repo, s, detail in rows:
                f.write(f"| `{repo}` | {s} | {detail} |\n")
    print(f"\n{len(models) + len(by_memory)} models, {failures} failure(s)")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
