#!/bin/bash
# Tests for install-llama.sh and llama-server-start.sh. Run with /bin/bash on
# macOS (bash 3.2, what the app uses). No network; everything is in a temp HOME.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME/models" "$HOME/.config/llama" "$HOME/Library/Logs" "$TMP/bin"
unset HF_TOKEN
FAILED=0
check() {  # name, haystack, needle
  if [[ "$2" == *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1"; echo "$2" | sed 's/^/      /'; FAILED=1; fi
}
check_not() {
  if [[ "$2" != *"$3"* ]]; then echo "ok    $1"; else echo "FAIL  $1"; echo "$2" | sed 's/^/      /'; FAILED=1; fi
}

# ── download_model with and without a Hugging Face token ─────────────────────
fn() { awk "/^$1\\(\\) \\{/,/^}/" "$ROOT/install-llama.sh"; }
{
  cat <<'H'
set -euo pipefail
info() { :; }; ok() { :; }; warn() { :; }
find_hf_cli() { return 1; }
curl() { printf 'CURL'; printf ' [%s]' "$@"; echo; return 1; }
MODELS_DIR="$HOME/models"; MODEL_REPO=o/r; MODEL_FILE=m.gguf
MODEL_PATH="$MODELS_DIR/m.gguf"; MODEL_LABEL="m (~1 GB)"; DEFAULT_PRESET=x
H
  fn model_is_valid
  fn download_model
  fn checksum_ok
  fn hf_file_sha256
  echo 'download_model || true; echo REACHED_END'
} > "$TMP/dl.sh"
out="$(/bin/bash "$TMP/dl.sh" 2>&1)"
check     "download without token: curl is called" "$out" "CURL [-fL]"
check     "download without token: script continues" "$out" "REACHED_END"
check_not "download without token: no auth header" "$out" "Authorization"
check_not "download without token: no empty argument" "$out" "[]"
out="$(HF_TOKEN=abc /bin/bash "$TMP/dl.sh" 2>&1)"
check     "download with token: auth header sent" "$out" "[-H] [Authorization: Bearer abc]"

# ── Reasoning effort passed to llama-server ──────────────────────────────────
cat > "$TMP/bin/server" <<'H'
#!/bin/bash
if [[ "$1" == "--help" ]]; then echo "--reasoning-effort LEVEL"; exit 0; fi
echo "ARGS $*"
H
chmod +x "$TMP/bin/server"
effort() {  # effort, accepted levels
  printf 'MODEL_PATH="/dev/null"\nREASONING_EFFORT="%s"\nMODEL_EFFORTS="%s"\n' "$1" "$2" > "$HOME/.config/llama/server.conf"
  LLAMA_SERVER_BIN="$TMP/bin/server" /bin/bash "$ROOT/llamamate/Resources/llama-server-start.sh" 2>/dev/null
}
Q4="xhigh high low off"
check     "effort: medium -> high on Qwen 4" "$(effort medium "$Q4")" "--reasoning-effort high"
check     "effort: minimal -> low on Qwen 4" "$(effort minimal "$Q4")" "--reasoning-effort low"
check     "effort: max -> xhigh on Qwen 4" "$(effort max "$Q4")" "--reasoning-effort xhigh"
check     "effort: accepted level unchanged" "$(effort low "$Q4")" "--reasoning-effort low"
check     "effort: xhigh -> high on low/medium/high" "$(effort xhigh "low medium high")" "--reasoning-effort high"
check     "effort: unrestricted model keeps medium" "$(effort medium "")" "--reasoning-effort medium"
check     "effort: default starts the server" "$(effort default "$Q4")" "ARGS"
check_not "effort: default passes no flag" "$(effort default "$Q4")" "--reasoning-effort"
check_not "effort: no near level -> not passed" "$(effort medium "low")" "--reasoning-effort"

# ── Split models and models that need a newer llama.cpp ──────────────────────
cat > "$TMP/bin/server" <<'H'
#!/bin/bash
[[ "$1" == "--version" ]] && { echo "$FAKE_VERSION" >&2; exit 0; }
[[ "$1" == "--help" ]] && exit 0
echo "ARGS $*"
H
# Huge sparse files, so the sum is above any Mac's memory.
mkfile -n 1g "$HOME/models/s-00001-of-00002.gguf"
mkfile -n 4000g "$HOME/models/s-00002-of-00002.gguf"
start() {  # version line, needed build, MB on disk
  printf 'MODEL_PATH="%s"\nMODEL_MIN_BUILD="%s"\nMODEL_ON_DISK_MB="%s"\n' "$HOME/models/s-00001-of-00002.gguf" "$2" "$3" > "$HOME/.config/llama/server.conf"
  FAKE_VERSION="$1" LLAMA_SERVER_BIN="$TMP/bin/server" /bin/bash "$ROOT/llamamate/Resources/llama-server-start.sh" 2>&1
}
NEW="version: 1.1.1-dev (build 13269, commit 467be7e23)"; OLD="version: 12182 (abc1234)"
check     "split: all parts count as memory" "$(start "$NEW" "" "")" "WARNING: model needs"
check_not "split: the part on disk does not" "$(start "$NEW" "" 4096000)" "WARNING: model needs"
check     "build: too old -> says so" "$(start "$OLD" 12969 0)" "needs llama.cpp build 12969 or newer; build 12182"
check     "build: too old -> still starts" "$(start "$OLD" 12969 0)" "ARGS -m"
check_not "build: new enough" "$(start "$NEW" 12969 0)" "or newer"
check     "build: unknown version still starts" "$(start "custom" 12969 0)" "ARGS -m"
check_not "build: unknown version -> no message" "$(start "custom" 12969 0)" "or newer"

[[ "$FAILED" -eq 0 ]] && echo "all script checks passed"
exit "$FAILED"
