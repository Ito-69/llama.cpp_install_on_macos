#!/usr/bin/env bash
#
# install-llama.sh — Fully automatic llama.cpp installer for macOS
#
# Created because llama.cpp releases don't include an installer —
# every update requires manually downloading, extracting, copying
# binaries, fixing Gatekeeper, and reconfiguring the shell.
# This script automates the entire workflow.
#
# The script auto-downloads the latest macOS build from GitHub if no bundle
# is found locally. You can also place a release archive (llama-bXXXX.zip
# / .tar.gz) or an extracted llama-bXXXX folder manually, then:
#
#   chmod +x install-llama.sh
#   ./install-llama.sh
#
# Works on macOS with zsh/bash. Detects shell and architecture automatically.
# Apple Silicon (M1–M4): requires arm64 archive. Intel Mac: requires x86_64.
#
# Options:
#   --status            show status (+ check GitHub for newer builds)
#   --check-update      only check for a newer build on GitHub
#   --download-update   download the latest macOS build from GitHub
#   --upgrade           = --download-update + --update --skip-server [--install-agent]
#   --no-github-check   skip GitHub check in --status
#   --list-models       list available model presets
#   --choose-model      interactive model selection
#   --model PRESET      qwen4b | qwen9b | gptoss20 | qwen27 | qwen38 | coder30
#   --update            update from a new archive (no model download)
#   --rollback          go back to the llama.cpp build used before the last update
#   --install-agent     install LaunchAgent (auto-start at login)
#   --uninstall-agent   remove LaunchAgent
#   --skip-download     skip model download
#   --skip-server       don't start llama-server at the end
#   --install-only      = --skip-download --skip-server
#   --port 8080         HTTP port (default: 8080)
#   --context 8192      context size (default: 8192)
#   --model-repo REPO   Hugging Face repo (manual override)
#   --model-file FILE   GGUF filename (manual override)
#   -h, --help          show this help
#
# Updating to a new release:
#   ./install-llama.sh --check-update          # check for newer build
#   ./install-llama.sh --download-update       # download + install
#   or manually: grab llama-bXXXX from https://github.com/ggml-org/llama.cpp/releases
#

set -euo pipefail

# ── Colors ─────────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
else
  RED=''; GREEN=''; YELLOW=''; BLUE=''; NC=''
fi

info()  { echo -e "${BLUE}[INFO]${NC}  $*" >&2; }
ok()    { echo -e "${GREEN}[OK]${NC}    $*" >&2; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*" >&2; }
err()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }
die()   { err "$@"; exit 1; }

# ── Default configuration ──────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_BIN="${HOME}/.local/bin"
LOCAL_LIB="${HOME}/.local/lib"
MODELS_DIR="${HOME}/models"
CONFIG_DIR="${HOME}/.config/llama"
CONFIG_FILE="${CONFIG_DIR}/server.conf"
# The build replaced by the last update, kept for --rollback.
PREVIOUS_DIR="${HOME}/Library/Application Support/LlamaMate/previous-llama"
LAUNCH_AGENT_LABEL="com.llama.cpp.server"
LAUNCH_AGENT_PLIST="${HOME}/Library/LaunchAgents/${LAUNCH_AGENT_LABEL}.plist"
START_SCRIPT="${HOME}/.local/bin/llama-server-start.sh"
LOG_OUT="${HOME}/Library/Logs/llama-server.log"
LOG_ERR="${HOME}/Library/Logs/llama-server.err.log"
SHELL_RCS=()

# Settings in server.conf, in file order: KEY|num or text|default.
# Same list as ServerConfig.settings in the app; CI checks that they match.
SETTINGS='MODEL_LABEL|text|
MODEL_REPO|text|
MODEL_FILE|text|
MODEL_PATH|text|
PORT|num|8080
CONTEXT|num|8192
HOST|text|127.0.0.1
API_KEY|text|
NGL|num|99
FA|num|1
CTK|text|q8_0
CTV|text|q8_0
THREADS|num|0
BATCH_SIZE|num|2048
UBATCH_SIZE|num|512
CACHE_REUSE|num|256
MLOCK|num|0
THREADS_BATCH|num|
REASONING_EFFORT|text|default
REASONING_BUDGET|num|
MTP|text|auto
MTP_DRAFT|num|4
MODEL_HAS_MTP|num|0
MODEL_EFFORTS|text|
MODEL_MIN_BUILD|num|0
MODEL_ON_DISK_MB|num|0
PARALLEL|num|
PROFILE|text|balanced'

# Sets every setting that is unset or empty to its default.
apply_setting_defaults() {
  local key type def
  while IFS='|' read -r key type def; do
    [[ -n "${!key-}" ]] || printf -v "$key" '%s' "$def"
  done <<< "$SETTINGS"
}

# Common names that may be set in the user's environment for something else.
unset PORT CONTEXT HOST
apply_setting_defaults
MODE_UPDATE=0
MODE_STATUS=0
MODE_CHECK_UPDATE=0
MODE_DOWNLOAD_UPDATE=0
MODE_UPGRADE=0
MODE_ROLLBACK=0
SKIP_GITHUB_CHECK=0
MODE_CHOOSE_MODEL=0
MODE_LIST_MODELS=0
GITHUB_REPO="ggml-org/llama.cpp"
GITHUB_API="https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=30"
SKIP_DOWNLOAD=0
SKIP_SERVER=0
INSTALL_AGENT=0
UNINSTALL_AGENT=0
RUN_MAIN=1
MODEL_PRESET=""

# Default model: what fits this Mac. An existing server.conf overrides it.
if [[ "$(sysctl -n hw.memsize 2>/dev/null || echo 0)" -ge 17179869184 ]]; then
  DEFAULT_PRESET="qwen9b"
  MODEL_LABEL="Qwen3.5 9B Q4_K_M (~5.7 GB)"
  MODEL_REPO="unsloth/Qwen3.5-9B-GGUF"
  MODEL_FILE="Qwen3.5-9B-Q4_K_M.gguf"
else
  DEFAULT_PRESET="qwen4b"
  MODEL_LABEL="Qwen3.5 4B Q4_K_M (~2.7 GB)"
  MODEL_REPO="unsloth/Qwen3.5-4B-GGUF"
  MODEL_FILE="Qwen3.5-4B-Q4_K_M.gguf"
fi
MODEL_PATH="${MODELS_DIR}/${MODEL_FILE}"

# ── Argument parsing ───────────────────────────────────────────────────────────
usage() {
  awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"
  exit 0
}

CLI_PORT=""; CLI_CONTEXT=""; CLI_MODEL_REPO=""; CLI_MODEL_FILE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --status)         MODE_STATUS=1; RUN_MAIN=0 ;;
    --check-update)   MODE_CHECK_UPDATE=1; RUN_MAIN=0 ;;
    --download-update) MODE_DOWNLOAD_UPDATE=1; RUN_MAIN=0 ;;
    --upgrade)         MODE_UPGRADE=1; RUN_MAIN=0 ;;
    --rollback)        MODE_ROLLBACK=1; RUN_MAIN=0 ;;
    --no-github-check) SKIP_GITHUB_CHECK=1 ;;
    --list-models)    MODE_LIST_MODELS=1; RUN_MAIN=0 ;;
    --choose-model)   MODE_CHOOSE_MODEL=1 ;;
    --model)          MODEL_PRESET="$2"; shift ;;
    --update)         MODE_UPDATE=1; SKIP_DOWNLOAD=1 ;;
    --install-agent)  INSTALL_AGENT=1 ;;
    --uninstall-agent) UNINSTALL_AGENT=1; RUN_MAIN=0 ;;
    --skip-download)  SKIP_DOWNLOAD=1 ;;
    --skip-server)    SKIP_SERVER=1 ;;
    --install-only)   SKIP_DOWNLOAD=1; SKIP_SERVER=1 ;;
    --port)           [[ "${2:-}" =~ ^[0-9]+$ ]] || die "--port must be a number"; PORT="$2"; CLI_PORT="$2"; shift ;;
    --context)        [[ "${2:-}" =~ ^[0-9]+$ ]] || die "--context must be a number"; CONTEXT="$2"; CLI_CONTEXT="$2"; shift ;;
    --model-repo)     MODEL_REPO="$2"; CLI_MODEL_REPO="$2"; shift ;;
    --model-file)     MODEL_FILE="$2"; CLI_MODEL_FILE="$2"; MODEL_PATH="${MODELS_DIR}/${MODEL_FILE}"; MODEL_HAS_MTP_RESET=1; shift ;;
    -h|--help)        usage ;;
    *)                die "Unknown argument: $1 (use --help)" ;;
  esac
  shift
done

# ── System checks ──────────────────────────────────────────────────────────────
[[ "$(uname -s)" == "Darwin" ]] || die "This script is for macOS only."

command -v unzip >/dev/null 2>&1 || die "Missing 'unzip'. Install Xcode Command Line Tools: xcode-select --install"
command -v codesign >/dev/null 2>&1 || die "Missing 'codesign'."
command -v curl >/dev/null 2>&1 || die "Missing 'curl'."

# ── Architecture detection (Apple Silicon vs Intel) ────────────────────────────
get_system_arch() {
  case "$(uname -m)" in
    arm64|aarch64) echo "arm64" ;;
    x86_64|amd64)  echo "x86_64" ;;
    *)             uname -m ;;
  esac
}

get_binary_arch() {
  local bin="$1" info
  [[ -f "$bin" ]] || { echo "unknown"; return; }
  info="$(file -b "$bin" 2>/dev/null || true)"
  if [[ "$info" == *"arm64"* ]]; then
    echo "arm64"
  elif [[ "$info" == *"x86_64"* ]]; then
    echo "x86_64"
  else
    echo "unknown"
  fi
}

check_architecture_compat() {
  local bundle="$1" sys_arch bin_arch
  sys_arch="$(get_system_arch)"
  bin_arch="$(get_binary_arch "${bundle}/llama-server")"

  info "System: ${sys_arch} | Bundle: ${bin_arch}"

  if [[ "$bin_arch" == "unknown" ]]; then
    warn "Cannot determine llama-server architecture — continuing…"
    return 0
  fi

  if [[ "$sys_arch" == "$bin_arch" ]]; then
    ok "Architecture matches (${sys_arch})"
    return 0
  fi

  die "Architecture mismatch!
  Your Mac:     ${sys_arch}
  llama bundle: ${bin_arch}

  You need to download the correct build:
    • Apple Silicon (M1/M2/M3/M4) → arm64 package
    • Intel Mac                    → x86_64 package

  GGUF models are the same for both — only the llama.cpp archive needs to change."
}

# ── Shell RC file detection ────────────────────────────────────────────────────
detect_shell_rc_files() {
  local shell_path shell_name
  shell_path="${SHELL:-}"
  shell_name="$(basename "${shell_path:-zsh}")"

  SHELL_RCS=()
  case "$shell_name" in
    zsh)
      SHELL_RCS=("${HOME}/.zshrc")
      ;;
    bash)
      # macOS: login shell reads .bash_profile; Linux: .bashrc
      if [[ "$(uname -s)" == "Darwin" ]]; then
        SHELL_RCS=("${HOME}/.bash_profile")
      else
        SHELL_RCS=("${HOME}/.bashrc")
      fi
      ;;
    fish)
      warn "Fish shell: manually add to ~/.config/fish/config.fish:"
      warn '  set -gx PATH $HOME/.local/bin $PATH'
      warn '  set -gx DYLD_LIBRARY_PATH $HOME/.local/lib $DYLD_LIBRARY_PATH'
      SHELL_RCS=()
      return 0
      ;;
    *)
      warn "Unknown shell (${shell_name}) — using ~/.profile"
      SHELL_RCS=("${HOME}/.profile")
      ;;
  esac

  info "Shell: ${shell_path:-?} (${shell_name}) → ${SHELL_RCS[*]:-(no RC file)}"
}

# ── Optional huggingface-cli discovery (fallback only) ─────────────────────────
find_hf_cli() {
  local candidate
  for candidate in \
    "$(command -v hf 2>/dev/null || true)" \
    "$(command -v huggingface-cli 2>/dev/null || true)" \
    "${HOME}/.local/bin/hf" \
    "${HOME}/.local/bin/huggingface-cli" \
    "${HOME}/miniconda3/bin/hf" \
    "${HOME}/anaconda3/bin/hf" \
    "/opt/homebrew/bin/hf" \
    "/usr/local/bin/hf" \
    "/opt/homebrew/bin/huggingface-cli" \
    "/usr/local/bin/huggingface-cli"
  do
    [[ -n "$candidate" && -x "$candidate" ]] && { echo "$candidate"; return 0; }
  done
  return 1
}

HF_CLI=""

# ── Configuration and model management ────────────────────────────────────────
sync_model_path() {
  MODEL_PATH="${MODELS_DIR}/${MODEL_FILE}"
}

load_config() {
  [[ -f "$CONFIG_FILE" ]] || return 0
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
  # Options given on the command line win over the saved configuration.
  PORT="${CLI_PORT:-$PORT}"
  CONTEXT="${CLI_CONTEXT:-$CONTEXT}"
  MODEL_REPO="${CLI_MODEL_REPO:-$MODEL_REPO}"
  if [[ -n "${CLI_MODEL_FILE:-}" ]]; then
    MODEL_FILE="$CLI_MODEL_FILE"
    MODEL_LABEL="$CLI_MODEL_FILE"
  fi
  sync_model_path
}

# Escape a value for safe use as a bash double-quoted string when the conf is
# sourced: backslash first, then ", $ and backtick; drop newlines.
sh_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//\$/\\\$}"
  s="${s//\`/\\\`}"
  s="${s//$'\n'/ }"
  s="${s//$'\r'/}"
  printf '%s' "$s"
}

# Replace a non-numeric value with a default (empty default = "auto"), warning
# on stderr. Protects against a hand-edited conf whose value is then re-sourced.
san_num() {
  local name="$1" def="$2" val="${!1-}"
  if [[ -n "$val" && ! "$val" =~ ^[0-9]+$ ]]; then
    warn "Invalid ${name}='${val}' in config; using '${def:-auto}'."
    printf -v "$name" '%s' "$def"
  fi
}

save_config() {
  local llama_ver=""
  mkdir -p "$CONFIG_DIR"
  [[ -x "${LOCAL_BIN}/llama-server" ]] && llama_ver="$(get_llama_version_string "${LOCAL_BIN}/llama-server")"

  # Non-digits in a numeric field -> default + warning.
  local key type def
  while IFS='|' read -r key type def; do
    [[ "$type" == num ]] && san_num "$key" "$def"
  done <<< "$SETTINGS"
  apply_setting_defaults
  case "${MTP:-auto}" in auto | off) ;; *) warn "Invalid MTP='${MTP}'; using auto"; MTP="auto" ;; esac
  # A different model may not have MTP heads; LlamaMate re-detects on launch.
  [[ "${MODEL_HAS_MTP_RESET:-0}" == "1" ]] && { MODEL_HAS_MTP=0; MODEL_EFFORTS=""; MODEL_MIN_BUILD=0; MODEL_ON_DISK_MB=0; }
  case "${REASONING_EFFORT:-default}" in
    default | minimal | low | medium | high | xhigh | max) ;;
    *) warn "Invalid REASONING_EFFORT='${REASONING_EFFORT}'; using default"; REASONING_EFFORT="default" ;;
  esac

  # Keep KEY=… / export KEY=… lines that LlamaMate does not manage (e.g. a
  # user's EXTRA_ARGS), so rewriting the file never drops them.
  local preserved="" managed
  managed="$(cut -d'|' -f1 <<< "$SETTINGS" | paste -sd'|' -)"
  if [[ -f "$CONFIG_FILE" ]]; then
    preserved="$(grep -E '^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*=' "$CONFIG_FILE" \
      | grep -vE "^[[:space:]]*(export[[:space:]]+)?(LLAMA_VERSION|${managed})=" \
      || true)"
  fi

  # Every field is written quoted and escaped so a re-`source` can never
  # execute embedded shell.
  {
    echo "# llama.cpp — generated by LlamaMate"
    echo "LLAMA_VERSION=\"$(sh_escape "$llama_ver")\""
    while IFS='|' read -r key type def; do
      echo "${key}=\"$(sh_escape "${!key}")\""
    done <<< "$SETTINGS"
  } > "$CONFIG_FILE"
  # May contain an API key — keep it owner-only.
  if [[ -n "$preserved" ]]; then
    printf '\n# ── Preserved (not managed by LlamaMate) ──\n%s\n' "$preserved" >> "$CONFIG_FILE"
  fi
  chmod 600 "$CONFIG_FILE" 2>/dev/null || true
}

apply_model_preset() {
  local preset
  preset="$(echo "$1" | tr '[:upper:]' '[:lower:]')"
  case "$preset" in
    1|qwen4b)
      MODEL_LABEL="Qwen3.5 4B Q4_K_M (~2.7 GB)"
      MODEL_REPO="unsloth/Qwen3.5-4B-GGUF"
      MODEL_FILE="Qwen3.5-4B-Q4_K_M.gguf"
      ;;
    2|qwen9b)
      MODEL_LABEL="Qwen3.5 9B Q4_K_M (~5.7 GB)"
      MODEL_REPO="unsloth/Qwen3.5-9B-GGUF"
      MODEL_FILE="Qwen3.5-9B-Q4_K_M.gguf"
      ;;
    3|gptoss20)
      MODEL_LABEL="gpt-oss 20B Q4_K_M (~11.6 GB)"
      MODEL_REPO="unsloth/gpt-oss-20b-GGUF"
      MODEL_FILE="gpt-oss-20b-Q4_K_M.gguf"
      ;;
    4|qwen27)
      MODEL_LABEL="Qwen3.6 27B MTP Q4_K_M (~17.1 GB)"
      MODEL_REPO="unsloth/Qwen3.6-27B-MTP-GGUF"
      MODEL_FILE="Qwen3.6-27B-Q4_K_M.gguf"
      ;;
    5|qwen38)
      MODEL_LABEL="Qwen3.8 27B Q4_K_M (~19.4 GB)"
      MODEL_REPO="ggml-org/Qwen3.8-27B-GGUF"
      MODEL_FILE="Qwen3.8-27B-Q4_K_M.gguf"
      ;;
    6|coder30)
      MODEL_LABEL="Qwen3 Coder 30B A3B Q4_K_M (~18.6 GB)"
      MODEL_REPO="unsloth/Qwen3-Coder-30B-A3B-Instruct-GGUF"
      MODEL_FILE="Qwen3-Coder-30B-A3B-Instruct-Q4_K_M.gguf"
      ;;
    # Older presets: no longer listed, still accepted.
    qwen7)
      MODEL_LABEL="Qwen2.5 7B Q4_K_M (~4.7 GB)"
      MODEL_REPO="bartowski/Qwen2.5-7B-Instruct-GGUF"
      MODEL_FILE="Qwen2.5-7B-Instruct-Q4_K_M.gguf"
      ;;
    qwen14)
      MODEL_LABEL="Qwen2.5 14B Q4_K_M (~8.4 GB)"
      MODEL_REPO="bartowski/Qwen2.5-14B-Instruct-GGUF"
      MODEL_FILE="Qwen2.5-14B-Instruct-Q4_K_M.gguf"
      ;;
    llama8)
      MODEL_LABEL="Llama 3.1 8B Q4_K_M (~5 GB)"
      MODEL_REPO="bartowski/Meta-Llama-3.1-8B-Instruct-GGUF"
      MODEL_FILE="Meta-Llama-3.1-8B-Instruct-Q4_K_M.gguf"
      ;;
    qwen32)
      MODEL_LABEL="Qwen2.5 32B Q4_K_M (~19 GB)"
      MODEL_REPO="bartowski/Qwen2.5-32B-Instruct-GGUF"
      MODEL_FILE="Qwen2.5-32B-Instruct-Q4_K_M.gguf"
      ;;
    *)
      die "Unknown preset: $1. Use: qwen4b | qwen9b | gptoss20 | qwen27 | qwen38 | coder30  (or --list-models)"
      ;;
  esac
  sync_model_path
  MODEL_HAS_MTP_RESET=1
  ok "Model: ${MODEL_LABEL}"
}

list_models_catalog() {
  echo ""
  echo "Available models (--model PRESET):"
  echo ""
  echo "  qwen4b    (1)  Qwen3.5 4B           ~2.7 GB  — 8 GB Macs"
  echo "  qwen9b    (2)  Qwen3.5 9B           ~5.7 GB  — best all-rounder, 16 GB+"
  echo "  gptoss20  (3)  gpt-oss 20B         ~11.6 GB  — reasoning levels, 24 GB+"
  echo "  qwen27    (4)  Qwen3.6 27B (MTP)   ~17.1 GB  — faster replies with MTP, 24 GB+"
  echo "  qwen38    (5)  Qwen3.8 27B         ~19.4 GB  — code and reasoning, 32 GB+"
  echo "  coder30   (6)  Qwen3 Coder 30B A3B ~18.6 GB  — coding agents, 32 GB+"
  echo ""
  echo "Recommended for this Mac: ${DEFAULT_PRESET}. More models: LlamaMate → Models…"
  echo ""
  echo "Examples:"
  echo "  ./install-llama.sh --model ${DEFAULT_PRESET}"
  echo "  ./install-llama.sh --choose-model"
  echo ""
}

choose_model_interactive() {
  local choice
  list_models_catalog
  if [[ ! -t 0 ]]; then
    die "Interactive selection requires a TTY. Use: --model ${DEFAULT_PRESET}"
  fi
  read -r -p "Choose [1-6] or preset name (${DEFAULT_PRESET}): " choice
  choice="${choice:-$DEFAULT_PRESET}"
  apply_model_preset "$choice"
  save_config
}

resolve_model_selection() {
  load_config
  if [[ -n "$MODEL_PRESET" ]]; then
    apply_model_preset "$MODEL_PRESET"
    save_config
  elif [[ "$MODE_CHOOSE_MODEL" -eq 1 ]]; then
    choose_model_interactive
  fi
}

if [[ "$MODE_LIST_MODELS" -eq 1 ]]; then
  list_models_catalog
  exit 0
fi

if [[ "$SKIP_DOWNLOAD" -eq 0 && "$RUN_MAIN" -eq 1 ]]; then
  HF_CLI="$(find_hf_cli 2>/dev/null || true)"
fi

# ── Finding / extracting the llama bundle ──────────────────────────────────────
is_llama_bundle() {
  local dir="$1"
  [[ -d "$dir" && -x "${dir}/llama-server" ]] || return 1
  [[ -f "${dir}/libllama.dylib" || -f "${dir}/libllama-common.dylib" ]] && return 0
  [[ -n "$(find "$dir" -maxdepth 1 -name 'libllama*.dylib' -print -quit 2>/dev/null)" ]]
}

# Extract build number from folder name: llama-b9159 → 9159
bundle_build_number() {
  local name="$1"
  local n
  n="$(basename "$name" | grep -oE '[bB][0-9]+' | tr -d 'bB' | head -1 || true)"
  if [[ -n "$n" ]]; then
    echo "$n"
  else
    # fallback: mtime
    stat -f%m "$name" 2>/dev/null || echo 0
  fi
}

get_llama_version_string() {
  local bin="$1" ver="" lib base
  if [[ ! -x "$bin" ]]; then
    echo "not installed"
    return
  fi

  export DYLD_LIBRARY_PATH="${LOCAL_LIB}:${DYLD_LIBRARY_PATH:-}"

  # 1) Try --version (accurate and fast: includes build number and commit)
  set +o pipefail
  ver="$("${bin}" --version 2>&1 | grep -m1 '^version: ' | sed 's/^version: //' | tr -d '\r' || true)"
  set -o pipefail
  if [[ -n "$ver" ]]; then
    echo "$ver"
    return
  fi

  # 2) strings in binary
  ver="$(strings "$bin" 2>/dev/null | grep -m1 '^version: ' | sed 's/^version: //' | tr -d '\r' || true)"
  if [[ -n "$ver" ]]; then
    echo "$ver"
    return
  fi

  # 3) Legacy dylib e.g. libllama.0.0.9159.dylib (build number >= 1000)
  for lib in "${LOCAL_LIB}"/libllama.0.0.[0-9]*.dylib; do
    [[ -f "$lib" ]] || continue
    base="$(basename "$lib" .dylib)"
    ver="${base##*.}"
    [[ "$ver" =~ ^[0-9]{3,}$ ]] && { echo "build ${ver}"; return; }
  done

  echo "unknown"
}

get_installed_build_number() {
  local b cmd
  export DYLD_LIBRARY_PATH="${LOCAL_LIB}:${DYLD_LIBRARY_PATH:-}"

  for cmd in "${LOCAL_BIN}/llama-cli" "${LOCAL_BIN}/llama-server"; do
    if [[ -x "$cmd" ]]; then
      b="$("$cmd" --version 2>&1 | sed -nE 's/.*build ([0-9]{3,}).*/\1/p' || true)"
      if [[ -n "$b" && "$b" -gt 0 ]]; then
        echo "$b"
        return
      fi
    fi
  done

  if [[ -f "$CONFIG_FILE" ]]; then
    b="$(grep -E '^LLAMA_VERSION=' "$CONFIG_FILE" 2>/dev/null | sed -nE 's/.*([0-9]{4,}).*/\1/p' || true)"
    [[ -n "$b" && "$b" -gt 0 ]] && { echo "$b"; return; }
  fi

  for lib in "${LOCAL_LIB}"/libllama.0.0.[0-9]*.dylib; do
    [[ -f "$lib" ]] || continue
    local base ver
    base="$(basename "$lib" .dylib)"
    ver="${base##*.}"
    [[ "$ver" =~ ^[0-9]{3,}$ ]] && { echo "$ver"; return; }
  done

  echo "0"
}

# ── GitHub — check and download new releases ───────────────────────────────────
github_fetch_latest_tag() {
  local json tag arch asset_suffix
  arch="$(get_system_arch)"
  case "$arch" in
    arm64)  asset_suffix="bin-macos-arm64.tar.gz" ;;
    x86_64) asset_suffix="bin-macos-x64.tar.gz" ;;
    *)      return 1 ;;
  esac
  json="$(curl -fsSL --connect-timeout 8 --max-time 25 \
    -H "Accept: application/vnd.github+json" \
    "${GITHUB_API}" 2>/dev/null)" || return 1
  tag="$(echo "$json" | python3 -c "
import json, sys
releases = json.load(sys.stdin)
for r in releases:
    if not isinstance(r, dict):
        continue
    assets = r.get('assets', [])
    for a in assets:
        name = a.get('name', '')
        if '${asset_suffix}' in name:
            print(r['tag_name'])
            sys.exit(0)
sys.exit(1)
" 2>/dev/null || echo "$json" | awk -v suffix="${asset_suffix}" '
  /"tag_name"/ { gsub(/.*"tag_name"[[:space:]]*:[[:space:]]*"/, ""); gsub(/".*/, ""); tag=$0 }
  /"name"/ && index($0, suffix) { if (tag != "") { print tag; exit } }
' 2>/dev/null)" || return 1
  [[ -n "$tag" ]] && echo "$tag"
}

github_normalize_tag() {
  local t="$1"
  t="${t#b}"
  t="${t#B}"
  echo "b${t}"
}

github_asset_name() {
  local tag arch
  tag="$(github_normalize_tag "$1")"
  arch="$(get_system_arch)"
  case "$arch" in
    arm64)  echo "llama-${tag}-bin-macos-arm64.tar.gz" ;;
    x86_64) echo "llama-${tag}-bin-macos-x64.tar.gz" ;;
    *)      echo "" ;;
  esac
}

github_release_url() {
  local tag asset
  tag="$(github_normalize_tag "$1")"
  asset="$(github_asset_name "$tag")"
  [[ -n "$asset" ]] || return 1
  echo "https://github.com/${GITHUB_REPO}/releases/download/${tag}/${asset}"
}

# True if FILE has the expected SHA-256. An empty EXPECTED means the server
# published no checksum: warn, but accept.
checksum_ok() {
  local file="$1" expected="$2"
  if [[ -z "$expected" ]]; then
    warn "No published checksum for $(basename "$file" .part) — skipping verification."
    return 0
  fi
  info "Verifying checksum …"
  [[ "$(shasum -a 256 "$file" | awk '{print $1}')" == "$expected" ]]
}

# SHA-256 GitHub publishes for a release asset ("" if unavailable).
github_asset_sha256() {
  local tag="$1" asset="$2"
  curl -fsSL --connect-timeout 8 --max-time 25 -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/${GITHUB_REPO}/releases/tags/${tag}" 2>/dev/null \
    | tr ',{' '\n\n' \
    | awk -v asset="$asset" '
        /^[[:space:]]*"name"[[:space:]]*:/ { cur = $0; sub(/^[^:]*:[[:space:]]*"/, "", cur); sub(/".*/, "", cur) }
        /^[[:space:]]*"digest"[[:space:]]*:/ && cur == asset && match($0, /sha256:[0-9a-f]+/) {
          if (!done) print substr($0, RSTART + 7, RLENGTH - 7); done = 1 }' || true
}

# SHA-256 Hugging Face publishes for a file ("" if unavailable).
# Usage: hf_file_sha256 URL [curl auth args…]
hf_file_sha256() {
  local url="$1" etag
  shift
  etag="$(curl -sI --connect-timeout 8 --max-time 25 "$@" "$url" 2>/dev/null \
    | tr -d '\r"' | awk 'tolower($1) == "x-linked-etag:" { print $2; exit }' || true)"
  [[ "$etag" =~ ^[0-9a-f]{64}$ ]] && echo "$etag"
  return 0
}

tag_build_number() {
  echo "$1" | tr -d 'bB' | grep -oE '^[0-9]+' || echo "0"
}

check_github_update() {
  local installed latest_tag latest_num asset url releases_url
  releases_url="https://github.com/${GITHUB_REPO}/releases"

  echo -e "  ${BLUE}GitHub:${NC}"
  latest_tag="$(github_fetch_latest_tag)" || {
    echo -e "    ${YELLOW}check failed${NC} (network or API rate limit)"
    echo -e "    ${releases_url}"
    return 1
  }

  installed="$(get_installed_build_number)"
  latest_num="$(tag_build_number "$latest_tag")"
  asset="$(github_asset_name "$latest_tag")"
  url="$(github_release_url "$latest_tag")"

  if [[ "$installed" == "0" ]]; then
    echo -e "    Latest build: ${GREEN}${latest_tag}${NC} (not installed)"
    echo -e "    ${releases_url}"
    [[ -n "$url" ]] && echo -e "    Download: ${url}"
    return 0
  fi

  if [[ "$installed" -ge "$latest_num" ]]; then
    echo -e "    ${GREEN}up to date${NC} — b${installed} (= ${latest_tag})"
  else
    echo -e "    ${YELLOW}newer version available${NC}: ${latest_tag} (installed: b${installed})"
    echo -e "    ${releases_url}"
    [[ -n "$url" ]] && echo -e "    Download: ${url}"
    print_update_next_steps "${latest_tag}"
  fi
  return 0
}

print_update_next_steps() {
  local tag="${1:-}"
  echo ""
  info "Next step:"
  if [[ -f "$LAUNCH_AGENT_PLIST" ]]; then
    echo "  ./install-llama.sh --update --skip-server --install-agent"
    echo ""
    info "LaunchAgent is active — the server will restart in the background (model stays untouched)."
  else
    echo "  ./install-llama.sh --update --skip-server"
    echo ""
    info "For auto-start at login:"
    echo "  ./install-llama.sh --install-agent"
  fi
  [[ -n "$tag" ]] && echo ""
  [[ -n "$tag" ]] && info "Full cycle (download + install):"
  [[ -n "$tag" ]] && echo "  ./install-llama.sh --download-update && ./install-llama.sh --update --skip-server$([[ -f "$LAUNCH_AGENT_PLIST" ]] && echo ' --install-agent')"
}

download_github_update() {
  local installed latest_tag latest_num asset url dest
  latest_tag="$(github_fetch_latest_tag)" || die "Failed to connect to GitHub API.
Check your internet connection or visit: https://github.com/${GITHUB_REPO}/releases"

  installed="$(get_installed_build_number)"
  latest_num="$(tag_build_number "$latest_tag")"

  if [[ "$installed" != "0" && "$installed" -ge "$latest_num" ]]; then
    ok "You already have the latest version (${latest_tag})"
    return 0
  fi

  asset="$(github_asset_name "$latest_tag")"
  [[ -n "$asset" ]] || die "No macOS build available for architecture $(get_system_arch)"
  url="$(github_release_url "$latest_tag")"
  dest="${SCRIPT_DIR}/${asset}"

  info "Downloading ${latest_tag} for $(get_system_arch) …"
  warn "The file may be hundreds of MB — please wait…"
  # Only a complete, verified archive gets its final name.
  rm -f "${dest}.part"
  curl -fL --progress-bar -o "${dest}.part" "$url" || { rm -f "${dest}.part"; die "Download failed: ${url}"; }
  if ! checksum_ok "${dest}.part" "$(github_asset_sha256 "$latest_tag" "$asset")"; then
    rm -f "${dest}.part"
    die "Checksum mismatch for ${asset}. The download was deleted; nothing was installed. Try again."
  fi
  mv -f "${dest}.part" "$dest"
  ok "Downloaded: ${dest}"
  print_update_next_steps "${latest_tag}"
}

# Select the newest extracted llama-* folder
select_newest_bundle_dir() {
  local item best="" best_n=0 n
  for item in "${SCRIPT_DIR}"/llama-*; do
    [[ -e "$item" ]] || continue
    [[ -d "$item" ]] || continue
    is_llama_bundle "$item" || continue
    n="$(bundle_build_number "$item")"
    if [[ -z "$best" ]] || [[ "$n" -gt "$best_n" ]]; then
      best="$item"
      best_n="$n"
    fi
  done
  [[ -n "$best" ]] && echo "$best"
}

# Select the newest llama-*.tar.gz / .zip archive
select_newest_archive() {
  local item best="" best_n=0 n
  for item in "${SCRIPT_DIR}"/llama-*.{zip,tar.gz,tgz,tar.xz} "${SCRIPT_DIR}"/llama-*.zip; do
    [[ -f "$item" ]] || continue
    n="$(bundle_build_number "$item")"
    if [[ -z "$best" ]] || [[ "$n" -gt "$best_n" ]]; then
      best="$item"
      best_n="$n"
    fi
  done
  [[ -n "$best" ]] && echo "$best"
}

# Extract archive and return the bundle directory path
extract_bundle_from_archive() {
  local item="$1" name extract_dir bundle_dir permanent
  name="$(basename "$item")"
  extract_dir="${SCRIPT_DIR}/.llama-extract-$$"
  mkdir -p "$extract_dir"
  info "Extracting: ${name}"

  case "$name" in
    *.zip) unzip -q -o "$item" -d "$extract_dir" ;;
    *.tar.gz|*.tgz) tar -xzf "$item" -C "$extract_dir" ;;
    *.tar.xz) tar -xJf "$item" -C "$extract_dir" ;;
    *)
      rm -rf "$extract_dir"
      die "Unsupported archive format: ${name}"
      ;;
  esac

  bundle_dir="$(find "$extract_dir" -maxdepth 3 -name llama-server -type f 2>/dev/null | head -1)"
  if [[ -z "$bundle_dir" ]]; then
    rm -rf "$extract_dir"
    die "Archive ${name} is corrupted or does not contain llama-server."
  fi

  bundle_dir="$(dirname "$bundle_dir")"
  permanent="${SCRIPT_DIR}/$(basename "$bundle_dir")"
  if [[ "$bundle_dir" != "$permanent" ]]; then
    rm -rf "$permanent" 2>/dev/null || true
    mv "$bundle_dir" "$permanent"
    bundle_dir="$permanent"
    rm -rf "$extract_dir"
  fi
  ok "Extracted bundle: ${bundle_dir}"
  echo "$bundle_dir"
}

# Remove older llama-b* folders after update
cleanup_old_bundle_dirs() {
  local keep_n="$1" item n
  [[ -n "$keep_n" ]] || return 0
  for item in "${SCRIPT_DIR}"/llama-*; do
    [[ -d "$item" ]] || continue
    is_llama_bundle "$item" || continue
    n="$(bundle_build_number "$item")"
    if [[ "$n" -lt "$keep_n" ]]; then
      info "Removing old folder: $(basename "$item") (b${n})"
      rm -rf "$item"
    fi
  done
}

find_and_prepare_bundle() {
  local bundle_dir="" bundle_n=0 archive="" archive_n=0

  info "Searching for llama bundle in: ${SCRIPT_DIR}"

  bundle_dir="$(select_newest_bundle_dir || true)"
  [[ -n "$bundle_dir" ]] && bundle_n="$(bundle_build_number "$bundle_dir")"

  archive="$(select_newest_archive || true)"
  [[ -n "$archive" ]] && archive_n="$(bundle_build_number "$archive")"

  # Newer source wins (archive b9444 > folder b9174)
  if [[ -n "$archive" && ( -z "$bundle_dir" || "$archive_n" -gt "$bundle_n" ) ]]; then
    if [[ -n "$bundle_dir" ]]; then
      info "Archive b${archive_n} is newer than folder b${bundle_n} — extracting…"
    fi
    bundle_dir="$(extract_bundle_from_archive "$archive")"
    [[ "$MODE_UPDATE" -eq 1 ]] && cleanup_old_bundle_dirs "$archive_n"
    echo "$bundle_dir"
    return 0
  fi

  if [[ -n "$bundle_dir" ]]; then
    ok "Found folder: ${bundle_dir} (b${bundle_n})"
    echo "$bundle_dir"
    return 0
  fi

  if [[ -n "$archive" ]]; then
    bundle_dir="$(extract_bundle_from_archive "$archive")"
    echo "$bundle_dir"
    return 0
  fi

  # No bundle found — auto-download from GitHub (skip in --update mode,
  # where --download-update already ran or the user placed an archive manually)
  if [[ "$MODE_UPDATE" -eq 0 ]]; then
    info "No local bundle found — checking GitHub for latest release…"
    download_github_update >&2 || die "No local bundle and GitHub download failed.

Place an archive manually from https://github.com/${GITHUB_REPO}/releases"
    # Retry with the newly downloaded archive
    archive="$(select_newest_archive || true)"
    if [[ -n "$archive" ]]; then
      info "Extracting downloaded bundle …"
      bundle_dir="$(extract_bundle_from_archive "$archive")"
      echo "$bundle_dir"
      return 0
    fi
  fi

  die "No llama bundle found in ${SCRIPT_DIR}.
Place one of the following in the same directory as this script:
  • llama-b9159/                    (extracted folder)
  • llama-b9159-bin-macos-arm64.tar.gz
  • llama-b9159.zip
Or run with --download-update to fetch the latest from GitHub."
}

# ── Stop running server ────────────────────────────────────────────────────────
# PIDs of llama-server processes running from our own install. Other copies
# (Homebrew's llama.cpp, other apps) are never touched.
our_server_pids() {
  local pid exe ours
  ours="$(cd -P "$LOCAL_BIN" 2>/dev/null && pwd)/llama-server"
  for pid in $(pgrep -x llama-server 2>/dev/null || true); do
    exe="$(lsof -a -p "$pid" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -1 || true)"
    if [[ "$exe" == "$ours" ]]; then echo "$pid"; fi
  done
}

# "name (PID n)" of a program other than our server listening on PORT, or "".
foreign_port_owner() {
  local pid
  pid="$(lsof -nP -t -iTCP:"${PORT}" -sTCP:LISTEN 2>/dev/null | head -1 || true)"
  [[ -n "$pid" ]] || return 0
  if [[ " $(our_server_pids | tr '\n' ' ') " != *" ${pid} "* ]]; then
    echo "$(basename "$(ps -p "$pid" -o comm= 2>/dev/null || echo unknown)") (PID ${pid})"
  fi
}

warn_if_port_taken() {
  local owner
  owner="$(foreign_port_owner)"
  [[ -n "$owner" ]] || return 1
  warn "Port ${PORT} is used by another program: ${owner}. It was left running."
  warn "Close it, or choose another port in LlamaMate → Server Settings (or --port)."
}

AGENT_WAS_LOADED=0

stop_llama_server() {
  local pids i
  # Unload the LaunchAgent first: its KeepAlive would restart the server.
  if launch_agent_loaded; then
    AGENT_WAS_LOADED=1
    launchctl bootout "gui/$(id -u)/${LAUNCH_AGENT_LABEL}" 2>/dev/null || true
    for i in 1 2 3 4 5 6 7 8 9 10; do launch_agent_loaded || break; sleep 1; done
  fi
  pids="$(our_server_pids)"
  [[ -n "$pids" ]] || return 0
  info "Stopping running llama-server …"
  kill $pids 2>/dev/null || true
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [[ -n "$(our_server_pids)" ]] || break
    sleep 1
  done
  pids="$(our_server_pids)"
  if [[ -n "$pids" ]]; then
    warn "Force stopping (kill -9) …"
    kill -9 $pids 2>/dev/null || true
    sleep 1
  fi
  if [[ -n "$(our_server_pids)" ]]; then warn "llama-server may still be running"; else ok "llama-server stopped"; fi
}

# launchd can refuse a bootstrap for a moment after a bootout, so retry.
load_launch_agent() {
  local i
  launchctl enable "gui/$(id -u)/${LAUNCH_AGENT_LABEL}" 2>/dev/null || true
  for i in 1 2 3 4 5; do
    if launchctl bootstrap "gui/$(id -u)" "$LAUNCH_AGENT_PLIST" 2>/dev/null || launch_agent_loaded; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# ── Replace an existing install, with rollback ─────────────────────────────────
# Files of the installed llama.cpp build in DIR_BIN / DIR_LIB, one per line.
# The start script and its user backups are not part of the build.
build_files() {
  local f
  for f in "$1"/llama-* "$1"/rpc-server "$2"/libggml*.dylib "$2"/libllama*.dylib "$2"/libmtmd*.dylib; do
    [[ -e "$f" || -L "$f" ]] || continue
    case "$(basename "$f")" in llama-server-start.sh*) continue ;; esac
    echo "$f"
  done
}

remove_installed_build() {
  local f
  build_files "$LOCAL_BIN" "$LOCAL_LIB" | while IFS= read -r f; do rm -f "$f"; done
}

ROLLBACK_ARMED=0
BACKUP_COMPLETE=0

# Moves the current build aside. Until finish_replace, any exit (error, die,
# Ctrl-C) puts it back.
begin_replace() {
  local f
  rm -rf "${PREVIOUS_DIR}.new"
  mkdir -p "${PREVIOUS_DIR}.new/bin" "${PREVIOUS_DIR}.new/lib"
  BACKUP_COMPLETE=0
  ROLLBACK_ARMED=1
  trap restore_on_exit EXIT
  trap 'exit 130' INT TERM HUP
  build_files "$LOCAL_BIN" "$LOCAL_LIB" | while IFS= read -r f; do
    case "$f" in
      *.dylib) mv "$f" "${PREVIOUS_DIR}.new/lib/" ;;
      *)       mv "$f" "${PREVIOUS_DIR}.new/bin/" ;;
    esac
  done
  BACKUP_COMPLETE=1
}

restore_on_exit() {
  local rc=$?
  [[ "$ROLLBACK_ARMED" -eq 1 ]] || return 0
  ROLLBACK_ARMED=0
  set +e
  warn "Something went wrong — restoring the previous llama.cpp build …"
  local f
  # Files still in place are the new build only once the backup was complete;
  # before that they are old files that had not been moved yet.
  [[ "$BACKUP_COMPLETE" -eq 1 ]] && remove_installed_build
  for f in "${PREVIOUS_DIR}.new/bin"/*; do [[ -e "$f" || -L "$f" ]] && mv -f "$f" "$LOCAL_BIN/"; done
  for f in "${PREVIOUS_DIR}.new/lib"/*; do [[ -e "$f" || -L "$f" ]] && mv -f "$f" "$LOCAL_LIB/"; done
  # Deletes the folder only if everything was moved back.
  rmdir "${PREVIOUS_DIR}.new/bin" "${PREVIOUS_DIR}.new/lib" "${PREVIOUS_DIR}.new" 2>/dev/null
  if build_runs "$LOCAL_BIN/llama-server" "$LOCAL_LIB"; then
    ok "Previous build restored"
  else
    err "The previous build could not be restored. Run ./install-llama.sh --install-only"
  fi
  resume_launch_agent
  [[ "$rc" -eq 0 ]] && rc=1
  exit "$rc"
}

finish_replace() {
  ROLLBACK_ARMED=0
  trap - EXIT INT TERM HUP
  rm -rf "$PREVIOUS_DIR"
  mv "${PREVIOUS_DIR}.new" "$PREVIOUS_DIR"
}

# Loads the LaunchAgent again if stop_llama_server unloaded it.
resume_launch_agent() {
  [[ "$AGENT_WAS_LOADED" -eq 1 && -f "$LAUNCH_AGENT_PLIST" ]] || return 0
  load_launch_agent || warn "Could not restart the server — use Start Server in LlamaMate."
  AGENT_WAS_LOADED=0
}

# True if the llama-server binary $1 starts with the libraries in $2.
build_runs() {
  [[ -x "$1" ]] && DYLD_LIBRARY_PATH="$2" "$1" --version >/dev/null 2>&1
}

# Checks a new build before the installed one is touched.
check_bundle_runs() {
  local bundle="$1" f
  xattr -dr com.apple.quarantine "$bundle" 2>/dev/null || true
  build_runs "${bundle}/llama-server" "$bundle" && return 0
  # Apple Silicon refuses unsigned binaries: sign and try once more.
  for f in "${bundle}"/*.dylib "${bundle}"/llama-*; do
    [[ -f "$f" ]] && codesign -s - --force "$f" 2>/dev/null || true
  done
  build_runs "${bundle}/llama-server" "$bundle" \
    || die "This llama.cpp build does not start on this Mac ($(basename "$bundle")). Nothing was changed."
}

# Swaps the installed build with the one kept from the last update.
rollback_build() {
  local now
  [[ -x "${PREVIOUS_DIR}/bin/llama-server" ]] || die "There is no previous llama.cpp build to go back to."
  build_runs "${PREVIOUS_DIR}/bin/llama-server" "${PREVIOUS_DIR}/lib" || die "The previous build does not start. Nothing was changed."
  load_config
  stop_llama_server
  begin_replace
  mkdir -p "$LOCAL_BIN" "$LOCAL_LIB"
  cp -Rp "${PREVIOUS_DIR}/bin/." "$LOCAL_BIN/"
  cp -Rp "${PREVIOUS_DIR}/lib/." "$LOCAL_LIB/"
  verify_install
  finish_replace
  save_config
  now="$(get_llama_version_string "${LOCAL_BIN}/llama-server")"
  ok "Now using the previous build: ${now}"
  info "Run --rollback again to switch back."
  resume_launch_agent
}

# ── Install binaries and libraries ─────────────────────────────────────────────
install_binaries() {
  local bundle="$1"
  info "Installing to ${LOCAL_BIN} and ${LOCAL_LIB} …"
  mkdir -p "$LOCAL_BIN" "$LOCAL_LIB" "$MODELS_DIR"

  cp -f "${bundle}"/llama-* "$LOCAL_BIN/" || die "Could not copy binaries to ${LOCAL_BIN}"
  [[ -f "${bundle}/rpc-server" ]] && cp -f "${bundle}/rpc-server" "$LOCAL_BIN/"
  cp -f "${bundle}"/*.dylib "$LOCAL_LIB/" || die "Could not copy libraries to ${LOCAL_LIB}"

  chmod +x "${LOCAL_BIN}"/llama-* 2>/dev/null || true
  [[ -f "${LOCAL_BIN}/rpc-server" ]] && chmod +x "${LOCAL_BIN}/rpc-server"

  ok "Copied binaries and libraries"
}

# ── Gatekeeper ─────────────────────────────────────────────────────────────────
fix_gatekeeper() {
  local f
  info "Removing quarantine flags and ad-hoc codesigning …"

  xattr -dr com.apple.quarantine "$LOCAL_LIB" "$LOCAL_BIN" 2>/dev/null || true

  for f in "${LOCAL_LIB}"/*.dylib; do
    [[ -f "$f" ]] && codesign -s - --force "$f" 2>/dev/null || warn "codesign: $f"
  done
  for f in "${LOCAL_BIN}"/llama-* "${LOCAL_BIN}"/rpc-server; do
    [[ -f "$f" ]] && codesign -s - --force "$f" 2>/dev/null || true
  done

  ok "Gatekeeper settings applied"
}

# ── Shell configuration (based on detected shell) ──────────────────────────────
configure_shell() {
  local marker="# llama.cpp (install-llama.sh)"
  local rc updated=0

  detect_shell_rc_files

  if [[ ${#SHELL_RCS[@]} -eq 0 ]]; then
    warn "No RC file to update — set PATH manually."
    export PATH="${LOCAL_BIN}:${PATH}"
    export DYLD_LIBRARY_PATH="${LOCAL_LIB}:${DYLD_LIBRARY_PATH:-}"
    return 0
  fi

  for rc in "${SHELL_RCS[@]}"; do
    touch "$rc"
    if grep -qF "$marker" "$rc" 2>/dev/null; then
      continue
    fi
    info "Adding settings to ${rc} …"
    cat >> "$rc" <<'EOF'

# llama.cpp (install-llama.sh)
export PATH="$HOME/.local/bin:$PATH"
export DYLD_LIBRARY_PATH="$HOME/.local/lib:$DYLD_LIBRARY_PATH"
EOF
    updated=1
    ok "Updated: ${rc}"
  done

  if [[ "$updated" -eq 0 ]]; then
    ok "Shell RC files are already configured"
  fi

  export PATH="${LOCAL_BIN}:${PATH}"
  export DYLD_LIBRARY_PATH="${LOCAL_LIB}:${DYLD_LIBRARY_PATH:-}"
}

# ── Verify llama-server ────────────────────────────────────────────────────────
verify_install() {
  info "Verifying llama-server …"
  if build_runs "${LOCAL_BIN}/llama-server" "$LOCAL_LIB"; then
    ok "llama-server works"
  else
    die "llama-server failed to start. Check Gatekeeper in System Settings → Privacy & Security"
  fi
}

# ── Download model ──────────────────────────────────────────────────────────────
# Downloads get their final name only when complete, so a GGUF signature is
# enough. (A size limit would reject small models and split models, whose first
# part can be only a few MB.)
model_is_valid() {
  [[ -f "$MODEL_PATH" && "$(head -c 4 "$MODEL_PATH" 2>/dev/null)" == "GGUF" ]]
}

download_model() {
  if model_is_valid; then
    ok "Model already exists: ${MODEL_PATH} ($(du -h "$MODEL_PATH" | cut -f1))"
    return 0
  fi

  # Remove broken symlinks or empty target
  if [[ -L "$MODEL_PATH" ]]; then
    rm -f "$MODEL_PATH"
  fi

  info "Downloading model: ${MODEL_REPO} / ${MODEL_FILE}"
  info "Target: ${MODEL_PATH}"
  warn "This is a large file (~${MODEL_LABEL##*~}) — may take several minutes…"

  mkdir -p "$MODELS_DIR"

  local url="https://huggingface.co/${MODEL_REPO}/resolve/main/${MODEL_FILE}"
  local temp_file="${MODEL_PATH}.download"

  local auth_header=()
  if [[ -n "${HF_TOKEN:-}" ]]; then
    auth_header=(-H "Authorization: Bearer ${HF_TOKEN}")
  elif [[ -f "${HOME}/.cache/huggingface/token" ]]; then
    local token
    token="$(cat "${HOME}/.cache/huggingface/token" 2>/dev/null | tr -d '[:space:]')"
    [[ -n "$token" ]] && auth_header=(-H "Authorization: Bearer ${token}")
  fi

  # Download using curl with resume support (-C -).
  # ${arr[@]+…}: macOS ships bash 3.2, where expanding an empty array under
  # `set -u` aborts the script (i.e. every install without a token).
  if curl -fL \
    --retry 5 \
    --retry-delay 2 \
    -C - \
    ${auth_header[@]+"${auth_header[@]}"} \
    --progress-bar \
    -o "$temp_file" \
    "$url"; then
    if ! checksum_ok "$temp_file" "$(hf_file_sha256 "$url" ${auth_header[@]+"${auth_header[@]}"})"; then
      rm -f "$temp_file"
      warn "Checksum mismatch — the damaged download was deleted. Try again."
      return 1
    fi
    mv "$temp_file" "$MODEL_PATH"
  else
    # Fallback to hf / huggingface-cli if present
    local hf_bin
    hf_bin="$(find_hf_cli 2>/dev/null || true)"
    if [[ -n "$hf_bin" && -x "$hf_bin" ]]; then
      warn "curl download interrupted; attempting fallback with $(basename "$hf_bin")…"
      "$hf_bin" download "$MODEL_REPO" "$MODEL_FILE" \
        --local-dir "$MODELS_DIR" \
        --local-dir-use-symlinks False || true
    fi
  fi

  if model_is_valid; then
    ok "Model ready: ${MODEL_PATH} ($(du -h "$MODEL_PATH" | cut -f1))"
    return 0
  else
    warn "Download incomplete or interrupted."
    info "You can resume downloading anytime by running:"
    echo "  ./install-llama.sh --model ${MODEL_PRESET:-$DEFAULT_PRESET}"
    echo "Or download models directly inside LlamaMate → Models…"
    return 1
  fi
}

# ── LAN IP (for local network access) ──────────────────────────────────────────
print_network_info() {
  local ip=""
  echo ""
  if [[ "${HOST}" == "0.0.0.0" ]]; then
    for iface in en0 en1; do
      ip="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
      [[ -n "$ip" ]] && break
    done
    ok "Server listening on all interfaces (local network)"
    echo -e "  ${GREEN}WebUI:${NC}    http://127.0.0.1:${PORT}"
    echo -e "  ${GREEN}API:${NC}      http://127.0.0.1:${PORT}/v1"
    if [[ -n "$ip" ]]; then
      echo -e "  ${GREEN}LAN WebUI:${NC} http://${ip}:${PORT}"
      echo -e "  ${GREEN}LAN API:${NC}   http://${ip}:${PORT}/v1"
    fi
  else
    ok "Server listening on ${HOST} only (this Mac)"
    echo -e "  ${GREEN}WebUI:${NC}    http://127.0.0.1:${PORT}"
    echo -e "  ${GREEN}API:${NC}      http://127.0.0.1:${PORT}/v1"
  fi
  print_test_instructions "127.0.0.1"
}

print_test_instructions() {
  local ip="${1:-127.0.0.1}"
  local base_url="http://${ip}:${PORT}"
  echo ""
  echo -e "${BLUE}══════════════════════════════════════════════════════════${NC}"
  echo -e "${BLUE}  How to use${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════${NC}"
  echo ""
  echo -e "  ${GREEN}Browser — WebUI (chat interface):${NC}"
  echo -e "    ${base_url}"
  echo ""
  echo -e "  ${GREEN}Browser — health check:${NC}"
  echo -e "    ${base_url}/health"
  echo ""
  echo -e "  ${GREEN}API (OpenAI-compatible):${NC}"
  echo -e "    ${base_url}/v1"
  echo ""
  echo -e "  ${GREEN}Terminal — quick test:${NC}"
  echo "    curl ${base_url}/v1/chat/completions \\"
  echo "      -H \"Content-Type: application/json\" \\"
  echo "      -d '{"
  echo '        "model": "llama",'
  echo '        "messages": [{"role": "user", "content": "Hello!"}]'
  echo "      }'"
  echo ""
  echo -e "  ${GREEN}Tip:${NC} The WebUI supports chat, PDF/images, multiple"
  echo -e "  conversations, JSON output, and more — all local, no setup."
  echo ""
}

# ── Status ──────────────────────────────────────────────────────────────────────
get_lan_ip() {
  local iface ip=""
  for iface in en0 en1; do
    ip="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
    [[ -n "$ip" ]] && { echo "$ip"; return 0; }
  done
  echo ""
}

server_is_running() {
  [[ -n "$(our_server_pids)" ]]
}

launch_agent_loaded() {
  launchctl print "gui/$(id -u)/${LAUNCH_AGENT_LABEL}" &>/dev/null
}

launch_agent_state() {
  local out state pid=""
  if [[ ! -f "$LAUNCH_AGENT_PLIST" ]]; then
    echo "not_installed"
    return
  fi
  if ! launch_agent_loaded; then
    echo "not_loaded"
    return
  fi
  out="$(launchctl print "gui/$(id -u)/${LAUNCH_AGENT_LABEL}" 2>/dev/null || true)"
  state="$(echo "$out" | awk '/^\tstate = / && $0 !~ /^\t\t/ { gsub(/.*state = /, ""); print; exit }')"
  pid="$(echo "$out" | awk '/^\tpid = / { gsub(/.*pid = /, ""); print; exit }')"
  if [[ "$state" == "running" ]]; then
    echo "running:${pid:-?}"
  else
    echo "loaded:${state:-unknown}"
  fi
}

show_status() {
  local ip ver model_status server_status agent_status
  load_config
  ip="$(get_lan_ip)"

  echo ""
  echo -e "${BLUE}══════════════════════════════════════════════════════════${NC}"
  echo -e "${BLUE}  llama.cpp — Status${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════${NC}"
  echo ""

  if [[ -x "${LOCAL_BIN}/llama-server" ]]; then
    ver="${LLAMA_VERSION:-}"
    if [[ -z "$ver" || "$ver" == "unknown" ]]; then
      ver="$(get_llama_version_string "${LOCAL_BIN}/llama-server")"
    fi
    echo -e "  ${GREEN}llama.cpp:${NC}  ${ver}"
    echo -e "  ${GREEN}Binaries:${NC}   ${LOCAL_BIN}"
  else
    echo -e "  ${RED}llama.cpp:${NC}  not installed"
  fi

  echo -e "  ${GREEN}Model:${NC}      ${MODEL_LABEL:-—}"
  echo -e "             ${MODEL_PATH}"
  if model_is_valid; then
    model_status="$(du -h "$MODEL_PATH" 2>/dev/null | cut -f1) — OK"
    echo -e "  ${GREEN}File:${NC}       ${model_status}"
  else
    echo -e "  ${YELLOW}File:${NC}       missing or incomplete"
  fi

  if server_is_running; then
    server_status="${GREEN}running${NC} (PID $(our_server_pids | head -1))"
  else
    server_status="${YELLOW}stopped${NC}"
  fi
  echo -e "  ${GREEN}Server:${NC}     ${server_status}"

  echo -e "  ${GREEN}Port:${NC}       ${PORT}"
  echo -e "  ${GREEN}WebUI:${NC}      http://127.0.0.1:${PORT}"
  echo -e "  ${GREEN}API:${NC}        http://127.0.0.1:${PORT}/v1"
  [[ -n "$ip" ]] && echo -e "  ${GREEN}LAN:${NC}        http://${ip}:${PORT}"

  local la_state
  la_state="$(launch_agent_state)"
  case "$la_state" in
    not_installed)
      agent_status="not installed (./install-llama.sh --install-agent)"
      ;;
    not_loaded)
      agent_status="${YELLOW}installed, not loaded${NC} → ./install-llama.sh --install-agent"
      ;;
    running:*)
      agent_status="${GREEN}active${NC} (LaunchAgent, PID ${la_state#running:})"
      ;;
    loaded:*)
      agent_status="${YELLOW}loaded, not running${NC} (${la_state#loaded:}) — ./install-llama.sh --install-agent"
      ;;
    spawn_scheduled|waiting|exited:*)
      agent_status="${YELLOW}restarting…${NC} (${la_state}) — ./install-llama.sh --install-agent"
      ;;
    *)
      agent_status="${YELLOW}unknown${NC}"
      ;;
  esac
  echo -e "  ${GREEN}LaunchAgent:${NC} ${agent_status}"

  [[ -f "$CONFIG_FILE" ]] && echo -e "  ${GREEN}Config:${NC}     ${CONFIG_FILE}"

  if [[ "$SKIP_GITHUB_CHECK" -eq 0 ]]; then
    echo ""
    check_github_update || true
  fi
  echo ""
}

# ── LaunchAgent (auto-start) ──────────────────────────────────────────────────
# ── Start script install (keeps user edits) ─────────────────────────────────
# SHA-256 of start scripts shipped by LlamaMate, so an unmodified older copy is
# replaced silently. Keep in sync with ConfigManager.knownShippedStartScriptHashes.
KNOWN_START_SCRIPT_HASHES="66488562d9ebb401d0517417c77488f239016cea5e6272ee9c66f70467257c72 cdfe5ee9e1ff5335038f811d68b589030b4b55067a0ca4ebbe50a82dae32f706"
START_SCRIPT_HASH_FILE="${CONFIG_DIR}/.start-script.sha256"
LOCAL_CONFIG_FILE="${CONFIG_DIR}/server.local.conf"

sha256_of() { shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'; }

# Copies $1 over the start script. If the installed script was edited by hand
# (not identical to $1, not a known shipped version and not the last version
# we installed), it is first saved as llama-server-start.sh.user-<timestamp>.
install_start_script() {
  local new="$1" cur stored bak
  if [[ -f "$START_SCRIPT" ]] && ! cmp -s "$new" "$START_SCRIPT"; then
    cur="$(sha256_of "$START_SCRIPT")"
    stored="$(cat "$START_SCRIPT_HASH_FILE" 2>/dev/null || true)"
    if [[ "$cur" != "$stored" && " ${KNOWN_START_SCRIPT_HASHES} " != *" ${cur} "* ]]; then
      bak="${START_SCRIPT}.user-$(date +%Y%m%d-%H%M%S)"
      cp -p "$START_SCRIPT" "$bak"
      warn "Your edited start script was saved as: ${bak}"
      warn "Put custom flags in ${LOCAL_CONFIG_FILE} (EXTRA_ARGS) — that file is never overwritten."
    fi
  fi
  cp -f "$new" "$START_SCRIPT"
  chmod +x "$START_SCRIPT"
  mkdir -p "$CONFIG_DIR"
  sha256_of "$START_SCRIPT" > "$START_SCRIPT_HASH_FILE" 2>/dev/null || true
  write_local_config_template
}

# Creates a commented server.local.conf once; never touches an existing one.
write_local_config_template() {
  [[ -e "$LOCAL_CONFIG_FILE" ]] && return 0
  mkdir -p "$CONFIG_DIR"
  cat > "$LOCAL_CONFIG_FILE" <<'LOCALCONF'
# server.local.conf — your own llama-server settings.
# LlamaMate never writes or overwrites this file, so it survives updates.
# It is read after server.conf, before the server starts.
#
# Extra llama-server flags (space-separated; values with spaces not supported):
# EXTRA_ARGS="-np 1"
#
# Many llama-server options can also be set as environment variables
# (used only when LlamaMate does not pass that flag itself):
# export LLAMA_ARG_N_PARALLEL=1
LOCALCONF
  chmod 600 "$LOCAL_CONFIG_FILE" 2>/dev/null || true
}

write_start_script() {
  load_config
  mkdir -p "$(dirname "$START_SCRIPT")"

  # Prefer the canonical start script shipped next to this installer (the app
  # places it in Application Support). Fall back to an embedded copy only when
  # it is not found, so there is a single source of truth in normal use.
  local src="${SCRIPT_DIR}/llama-server-start.sh"
  if [[ -f "$src" ]]; then
    install_start_script "$src"
    ok "Start script (bundled): ${START_SCRIPT}"
    return 0
  fi

  # Fallback — keep byte-for-byte in sync with
  # llamamate/Resources/llama-server-start.sh
  local tmp
  tmp="$(mktemp "${START_SCRIPT}.new.XXXXXX")"
  cat > "$tmp" <<'SCRIPT'
#!/usr/bin/env bash
#
# llama-server-start.sh — launches llama-server from ~/.config/llama/server.conf
#
# SINGLE SOURCE OF TRUTH. Do not fork this logic.
#   • The app bundles this file in LlamaMate.app/Contents/Resources and copies
#     it verbatim to ~/.local/bin/llama-server-start.sh (ConfigManager.writeStartScript).
#   • install-llama.sh (write_start_script) copies this file when it is found
#     next to the installer, and only falls back to an embedded copy otherwise.
#
set -euo pipefail

CONFIG="${HOME}/.config/llama/server.conf"
[[ -f "$CONFIG" ]] && source "$CONFIG"

# User-owned overrides. LlamaMate never writes this file, so anything here
# survives app and llama.cpp updates. Loaded before validation, so its values
# are checked like the rest. Use it for EXTRA_ARGS or `export LLAMA_ARG_*=…`.
LOCAL_CONFIG="${HOME}/.config/llama/server.local.conf"
[[ -f "$LOCAL_CONFIG" ]] && source "$LOCAL_CONFIG"

BIN="${LLAMA_SERVER_BIN:-${HOME}/.local/bin/llama-server}"
export PATH="${HOME}/.local/bin:${PATH}"
export DYLD_LIBRARY_PATH="${HOME}/.local/lib:${DYLD_LIBRARY_PATH:-}"

# ── Sanitize numeric settings ────────────────────────────────────────────────
# server.conf is sourced, so a hand-edited non-numeric value could misbehave;
# any numeric field that isn't all digits falls back to its default with a
# warning. (Empty THREADS_BATCH means "auto" and is left empty.)
san() {
  local name="$1" def="$2" val="${!1-}"
  if [[ -n "$val" && ! "$val" =~ ^[0-9]+$ ]]; then
    echo "[LlamaMate] Invalid ${name}='${val}' in server.conf; using '${def:-auto}'." >&2
    printf -v "$name" '%s' "$def"
  fi
}
san PORT 8080
san CONTEXT 8192
san NGL 99
san THREADS 0
san BATCH_SIZE 2048
san UBATCH_SIZE 512
san CACHE_REUSE 256
san THREADS_BATCH ""
san REASONING_BUDGET ""
san MTP_DRAFT 4
san PARALLEL 1
san MODEL_MIN_BUILD 0
san MODEL_ON_DISK_MB 0
MODEL_MIN_BUILD="${MODEL_MIN_BUILD:-0}"
MODEL_ON_DISK_MB="${MODEL_ON_DISK_MB:-0}"

# ── Effective values (with defaults) ─────────────────────────────────────────
FA_VAL="${FA:-1}"
CTK_VAL="${CTK:-q8_0}"
CTV_VAL="${CTV:-q8_0}"
CTX_VAL="${CONTEXT:-8192}"
CACHE_REUSE="${CACHE_REUSE:-256}"
MTP_DRAFT="${MTP_DRAFT:-4}"
if [[ "${MTP_DRAFT}" -lt 1 || "${MTP_DRAFT}" -gt 16 ]]; then MTP_DRAFT=4; fi

# ── Flash Attention / KV-cache guard ─────────────────────────────────────────
# On Metal a quantized KV cache (q8_0/q4_0) requires Flash Attention. If a
# hand-edited server.conf turns FA off while leaving a quantized cache type,
# llama-server refuses to start — so fall back to f16 and warn.
case "$FA_VAL" in
  0 | off | OFF | false | no)
    if [[ "$CTK_VAL" != "f16" || "$CTV_VAL" != "f16" ]]; then
      echo "[LlamaMate] Flash Attention is off; forcing f16 KV cache (quantized KV requires FA on Metal)." >&2
      CTK_VAL="f16"
      CTV_VAL="f16"
    fi
    ;;
esac

# ── RAM warning (non-blocking) ───────────────────────────────────────────────
TOTAL_RAM=$(sysctl -n hw.memsize 2>/dev/null || echo 0)
# A split model is several files (…-00001-of-00003.gguf): count them all.
MODEL_FIRST="${MODEL_PATH:-/dev/null}"
MODEL_SIZE=0
if [[ "$MODEL_FIRST" =~ ^(.*)-[0-9]{5}-of-([0-9]{5})\.gguf$ ]]; then
  for part in "${BASH_REMATCH[1]}"-[0-9][0-9][0-9][0-9][0-9]-of-"${BASH_REMATCH[2]}".gguf; do
    MODEL_SIZE=$(( MODEL_SIZE + $(stat -f%z "$part" 2>/dev/null || echo 0) ))
  done
else
  MODEL_SIZE=$(stat -f%z "$MODEL_FIRST" 2>/dev/null || echo 0)
fi
# MODEL_ON_DISK_MB (written by LlamaMate) is the part read from disk when needed.
MODEL_SIZE=$(( MODEL_SIZE - MODEL_ON_DISK_MB * 1048576 ))
[ "$MODEL_SIZE" -lt 0 ] && MODEL_SIZE=0
CTX_FACTOR=$(( CTX_VAL / 8192 ))
[ "$CTX_FACTOR" -lt 1 ] && CTX_FACTOR=1
case "$CTK_VAL" in
  q4_0) CTX_RAM=$(( (MODEL_SIZE / 12) * CTX_FACTOR )) ;;
  q8_0) CTX_RAM=$(( (MODEL_SIZE / 6) * CTX_FACTOR )) ;;
  *)    CTX_RAM=$(( (MODEL_SIZE / 3) * CTX_FACTOR )) ;;
esac
NEEDED=$(( MODEL_SIZE + CTX_RAM ))
if [ "$TOTAL_RAM" -gt 0 ] && [ "$NEEDED" -gt "$TOTAL_RAM" ]; then
  echo "[LlamaMate] WARNING: model needs ~$(( NEEDED / 1073741824 )) GB RAM but system has $(( TOTAL_RAM / 1073741824 )) GB; it may be killed under memory pressure." >&2
fi

# ── Capability detection ─────────────────────────────────────────────────────
# Only pass flags the installed binary understands, so older llama.cpp builds
# do not fail on unknown options.
HELP="$("$BIN" --help 2>&1 || true)"
supports() { grep -q -- "$1" <<<"$HELP"; }

# MODEL_MIN_BUILD (written by LlamaMate) is the llama.cpp build the model needs.
# Only a message: an unknown version or a custom build may still work.
if [[ "$MODEL_MIN_BUILD" -gt 0 ]]; then
  BUILD="$("$BIN" --version 2>&1 | sed -nE 's/^version:.*build ([0-9]+).*/\1/p; s/^version: ([0-9]+) .*/\1/p' | head -n 1 || true)"
  if [[ -n "$BUILD" && "$BUILD" -gt 0 && "$BUILD" -lt "$MODEL_MIN_BUILD" ]]; then
    echo "[LlamaMate] This model needs llama.cpp build ${MODEL_MIN_BUILD} or newer; build ${BUILD} is installed. Choose 'Check for llama.cpp Update…' in the LlamaMate menu." >&2
  fi
fi

# ── Build argument list ──────────────────────────────────────────────────────
ARGS=(
  -m "${MODEL_PATH}"
  -c "${CTX_VAL}"
  --port "${PORT:-8080}"
  --host "${HOST:-127.0.0.1}"
  -ngl "${NGL:-99}"
  -fa "${FA_VAL}"
  -b "${BATCH_SIZE:-2048}"
  -ub "${UBATCH_SIZE:-512}"
)

# Threads: 0/empty = let llama.cpp choose (it picks the performance cores).
# Passing "-t 0" would make llama.cpp use *all* cores, efficiency cores too.
if [[ -n "${THREADS:-}" && "${THREADS}" != "0" ]]; then
  ARGS+=( -t "${THREADS}" )
fi

# KV cache type flags, only if this build understands them.
if supports '--cache-type-k' || supports '-ctk,'; then
  ARGS+=( -ctk "${CTK_VAL}" -ctv "${CTV_VAL}" )
fi

# API key, only if one is configured. Prefer --api-key-file (keeps the secret
# out of the process argument list) and fall back to --api-key.
KEY_FILE="${HOME}/.config/llama/api_key"
if [[ -n "${API_KEY:-}" ]]; then
  if supports '--api-key-file'; then
    mkdir -p "$(dirname "$KEY_FILE")"
    ( umask 077; printf '%s\n' "${API_KEY}" > "$KEY_FILE" )
    ARGS+=( --api-key-file "$KEY_FILE" )
  elif supports '--api-key'; then
    ARGS+=( --api-key "${API_KEY}" )
  fi
else
  # No key configured — never leave a stale key file on disk.
  rm -f "$KEY_FILE"
fi

# ── Optional performance flags (each gated on --help support) ────────────────
# Prompt/chat KV reuse across requests.
if [[ "${CACHE_REUSE}" != "0" ]] && supports '--cache-reuse'; then
  ARGS+=( --cache-reuse "${CACHE_REUSE}" )
fi

# Keep the model resident in RAM. Newer builds use -lm mmap+mlock; older ones
# use --mlock; if neither exists, skip with a note.
if [[ "${MLOCK:-0}" == "1" ]]; then
  if supports '--load-mode'; then
    ARGS+=( -lm mmap+mlock )
  elif supports '--mlock'; then
    ARGS+=( --mlock )
  else
    echo "[LlamaMate] mlock not supported by this llama-server; skipping." >&2
  fi
fi

# Separate thread count for prompt/batch processing.
if [[ -n "${THREADS_BATCH:-}" ]] && { supports '-tb,' || supports '--threads-batch'; }; then
  ARGS+=( -tb "${THREADS_BATCH}" )
fi

# ── Reasoning controls ───────────────────────────────────────────────────────
# Effort level is handed to the model's chat template; it only has an effect on
# models whose template understands it (e.g. gpt-oss). "default" = don't pass.
# MODEL_EFFORTS (written by LlamaMate from the GGUF chat template) lists the only
# levels the model accepts; empty = no restriction known. Some templates (Qwen 4)
# fail every request on any other level, so use the nearest accepted one.
if [[ -n "${MODEL_EFFORTS:-}" ]]; then
  accepts_effort() { [[ " ${MODEL_EFFORTS} " == *" $1 "* ]]; }
  case "${REASONING_EFFORT:-default}" in
    minimal) EFFORT_ALT="low" ;;
    medium)  EFFORT_ALT="high" ;;
    xhigh)   EFFORT_ALT="max high" ;;
    max)     EFFORT_ALT="xhigh high" ;;
    *)       EFFORT_ALT="" ;;
  esac
  if [[ "${REASONING_EFFORT:-default}" != "default" ]] && ! accepts_effort "${REASONING_EFFORT}"; then
    EFFORT_NEW="default"
    for level in ${EFFORT_ALT}; do
      if accepts_effort "$level"; then EFFORT_NEW="$level"; break; fi
    done
    echo "[LlamaMate] This model does not accept reasoning effort '${REASONING_EFFORT}' (accepts: ${MODEL_EFFORTS}); using '${EFFORT_NEW}'." >&2
    REASONING_EFFORT="${EFFORT_NEW}"
  fi
fi
case "${REASONING_EFFORT:-default}" in
  "" | default) ;;
  minimal | low | medium | high | xhigh | max)
    if supports '--reasoning-effort'; then
      ARGS+=( --reasoning-effort "${REASONING_EFFORT}" )
    else
      echo "[LlamaMate] --reasoning-effort not supported by this llama-server; update llama.cpp. Skipping." >&2
    fi
    ;;
  *)
    echo "[LlamaMate] Invalid REASONING_EFFORT='${REASONING_EFFORT}' in server.conf; ignoring." >&2
    ;;
esac

# Thinking token limit — works for any thinking model (Qwen3, DeepSeek-R1, …).
# Empty = unlimited. 0 = no thinking. N>0 needs a build with real budgets;
# older builds only accept -1/0, so N>0 is skipped there instead of crashing.
if [[ -n "${REASONING_BUDGET:-}" ]] && supports '--reasoning-budget'; then
  if [[ "${REASONING_BUDGET}" == "0" ]] || supports 'N>0 for token budget'; then
    ARGS+=( --reasoning-budget "${REASONING_BUDGET}" )
    if [[ "${REASONING_BUDGET}" != "0" ]] && supports '--reasoning-budget-message'; then
      ARGS+=( --reasoning-budget-message "Okay, I have thought enough. Let me give the final answer now." )
    fi
  else
    echo "[LlamaMate] This llama-server only supports a thinking limit of 0 (off); update llama.cpp for token limits. Skipping." >&2
  fi
fi

# ── Parallel slots ───────────────────────────────────────────────────────────
# Empty = 1 slot (one user, one app: fastest, least memory, best with MTP).
# 0 = llama.cpp auto (4 slots sharing one KV pool). An explicit -np turns
# the shared pool off and splits the context between slots, so for N > 1 we
# also ask for a unified KV cache: every slot can use the full context.
PARALLEL="${PARALLEL:-1}"
if [[ "${PARALLEL}" != "0" ]] && { supports '--parallel' || supports '-np,'; }; then
  ARGS+=( -np "${PARALLEL}" )
  if [[ "${PARALLEL}" -gt 1 ]] && supports '--kv-unified'; then
    ARGS+=( --kv-unified )
  fi
fi

# ── User extra flags (parsed here so built-in options can defer to them) ─────
# EXTRA_ARGS (best kept in server.local.conf) is appended last, so it can also
# override anything above. Space-separated; values containing spaces are not
# supported. Flags are passed as-is: an unknown flag stops the server, and the
# error shows in the server log.
EXTRA=()
if [[ -n "${EXTRA_ARGS:-}" ]]; then
  read -r -a EXTRA <<< "${EXTRA_ARGS}" || true
fi

# ── MTP speculative decoding ─────────────────────────────────────────────────
# MODEL_HAS_MTP is written by LlamaMate after reading the model's GGUF header
# (nextn_predict_layers > 0 and *.nextn.* tensors present). Drafts are checked
# by the main model, so output quality is unchanged. Skipped when EXTRA_ARGS
# already sets a --spec-type, so the user's choice wins.
if [[ "${MTP:-auto}" != "off" && "${MODEL_HAS_MTP:-0}" == "1" && " ${EXTRA_ARGS:-} " != *" --spec-type "* ]]; then
  if supports 'draft-mtp'; then
    ARGS+=( --spec-type draft-mtp )
    if supports '--spec-draft-n-max'; then
      ARGS+=( --spec-draft-n-max "${MTP_DRAFT:-4}" )
    fi
  else
    echo "[LlamaMate] Model has MTP heads, but this llama-server has no draft-mtp; update llama.cpp. Skipping." >&2
  fi
fi

if [[ ${#EXTRA[@]} -gt 0 ]]; then
  ARGS+=( "${EXTRA[@]}" )
  echo "[LlamaMate] Extra flags (EXTRA_ARGS): ${EXTRA[*]}" >&2
fi

# ── Log rotation ─────────────────────────────────────────────────────────────
# launchd opens the log files in append mode, so trimming them here (before the
# server starts writing) is safe: subsequent writes go to the new EOF.
rotate_log() {
  local lf="$1" sz tmp
  [[ -f "$lf" ]] || return 0
  sz=$(stat -f%z "$lf" 2>/dev/null || echo 0)
  if [[ "$sz" -gt 20971520 ]]; then   # > 20 MB
    tmp="${lf}.rot.$$"
    if tail -c 5242880 "$lf" > "$tmp" 2>/dev/null; then  # keep last 5 MB
      cat "$tmp" > "$lf"
    fi
    rm -f "$tmp"
  fi
}
rotate_log "${HOME}/Library/Logs/llama-server.log"
rotate_log "${HOME}/Library/Logs/llama-server.err.log"

exec "$BIN" "${ARGS[@]}"
SCRIPT
  install_start_script "$tmp"
  rm -f "$tmp"
  ok "Start script (embedded fallback): ${START_SCRIPT}"
}

write_launch_agent_files() {
  save_config
  write_start_script
  mkdir -p "${HOME}/Library/LaunchAgents" "${HOME}/Library/Logs"

  cat > "$LAUNCH_AGENT_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LAUNCH_AGENT_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${START_SCRIPT}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>10</integer>
  <key>StandardOutPath</key>
  <string>${LOG_OUT}</string>
  <key>StandardErrorPath</key>
  <string>${LOG_ERR}</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>${HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin</string>
    <key>DYLD_LIBRARY_PATH</key>
    <string>${HOME}/.local/lib</string>
  </dict>
</dict>
</plist>
PLIST
  ok "LaunchAgent configuration ready: ${LAUNCH_AGENT_PLIST}"
}

bootstrap_launch_agent() {
  if ! [[ -x "${LOCAL_BIN}/llama-server" ]]; then
    die "Please install llama.cpp first (without --install-only)."
  fi

  if ! model_is_valid; then
    warn "LaunchAgent configured but not started yet (no valid model in ${MODELS_DIR})."
    info "Once a model is downloaded, start the server from LlamaMate menu or run:"
    echo "  ./install-llama.sh --install-agent"
    return 0
  fi

  stop_llama_server
  warn_if_port_taken || true
  load_launch_agent || die "launchctl could not load ${LAUNCH_AGENT_PLIST}"
  AGENT_WAS_LOADED=0
  sleep 2

  ok "LaunchAgent installed and running"
  info "Logs: ${LOG_OUT}"

  if server_is_running; then
    ok "llama-server is running via LaunchAgent"
    print_network_info
  else
    warn "Server didn't start. Check: tail -50 ${LOG_ERR}"
  fi
}

install_launch_agent() {
  write_launch_agent_files
  bootstrap_launch_agent
}

uninstall_launch_agent() {
  stop_llama_server
  if [[ -f "$LAUNCH_AGENT_PLIST" ]]; then
    launchctl bootout "gui/$(id -u)" "$LAUNCH_AGENT_PLIST" 2>/dev/null || true
    rm -f "$LAUNCH_AGENT_PLIST"
    ok "LaunchAgent removed"
  else
    info "LaunchAgent is not installed"
  fi
}

# ── Start the server ───────────────────────────────────────────────────────────
start_server() {
  stop_llama_server
  if warn_if_port_taken; then return 1; fi

  info "Starting llama-server in background …"
  mkdir -p "$(dirname "${LOG_OUT}")"
  print_network_info

  nohup "${LOCAL_BIN}/llama-server" \
    -m "$MODEL_PATH" \
    -c "$CONTEXT" \
    --port "$PORT" \
    --host "$HOST" \
    > "${LOG_OUT}" 2> "${LOG_ERR}" &

  local pid=$!
  disown "$pid" 2>/dev/null || true

  sleep 2
  if server_is_running; then
    ok "llama-server started (PID $(our_server_pids | head -1))"
    info "Stdout: ${LOG_OUT}"
    info "Errors: ${LOG_ERR}"
  else
    warn "Server may not have started. Check: tail -50 ${LOG_ERR}"
  fi
}

# ── Uninstall info ──────────────────────────────────────────────────────────────
print_uninstall_info() {
  echo -e "${BLUE}══════════════════════════════════════════════════════════${NC}"
  echo -e "${BLUE}  Uninstall — remove llama.cpp completely${NC}"
  echo -e "${BLUE}══════════════════════════════════════════════════════════${NC}"
  echo ""
  echo "  ./install-llama.sh --uninstall-agent"
  echo "  rm -rf ${LOCAL_BIN}/llama-* ${LOCAL_BIN}/rpc-server"
  echo "  rm -rf ${LOCAL_BIN}/llama-server-start.sh"
  echo "  rm -rf ${LOCAL_LIB}/libggml*.dylib ${LOCAL_LIB}/libllama*.dylib ${LOCAL_LIB}/libmtmd*.dylib"
  echo "  rm -rf ${CONFIG_DIR}"
  echo "  rm -rf ${MODELS_DIR}/*.gguf"
  echo ""
  echo -e "  ${YELLOW}Shell RC file:${NC} edit ~/.zshrc or ~/.bash_profile"
  echo -e "    and remove the ${YELLOW}# llama.cpp (install-llama.sh)${NC} section"
  echo ""
}

# ── MAIN ───────────────────────────────────────────────────────────────────────
main() {
  local bundle sys_arch old_ver new_ver bundle_name

  echo ""
  if [[ "$MODE_UPDATE" -eq 1 ]]; then
    echo -e "${BLUE}══════════════════════════════════════════════════════════${NC}"
    echo -e "${BLUE}  llama.cpp — UPDATE (macOS)${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════${NC}"
  else
    echo -e "${BLUE}══════════════════════════════════════════════════════════${NC}"
    echo -e "${BLUE}  llama.cpp — Automated Installer (macOS)${NC}"
    echo -e "${BLUE}══════════════════════════════════════════════════════════${NC}"
  fi
  echo ""

  resolve_model_selection

  sys_arch="$(get_system_arch)"
  info "macOS $(sw_vers -productVersion 2>/dev/null || echo '?') | CPU: ${sys_arch}"
  info "Model: ${MODEL_LABEL} → ${MODEL_FILE}"

  if [[ "$MODE_UPDATE" -eq 1 ]]; then
    old_ver="$(get_llama_version_string "${LOCAL_BIN}/llama-server")"
    info "Current version: ${old_ver}"
  fi

  bundle="$(find_and_prepare_bundle)"
  bundle="${bundle//$'\n'/}"
  bundle="${bundle%%$'\r'*}"
  [[ -d "$bundle" && -x "${bundle}/llama-server" ]] \
    || die "Invalid bundle path: «${bundle}»"
  bundle_name="$(basename "$bundle")"
  check_architecture_compat "$bundle"

  new_ver="$(get_llama_version_string "${bundle}/llama-server")"
  info "New bundle: ${bundle_name} (${new_ver})"

  # The new build must start before the installed one is touched, and the
  # installed one is restored if anything fails until finish_replace.
  check_bundle_runs "$bundle"
  local replacing=0
  if [[ -e "${LOCAL_BIN}/llama-server" ]]; then
    replacing=1
    stop_llama_server
    begin_replace
  fi
  install_binaries "$bundle"
  fix_gatekeeper
  verify_install
  [[ "$replacing" -eq 1 ]] && finish_replace
  configure_shell
  save_config
  write_start_script

  if [[ "$INSTALL_AGENT" -eq 1 ]]; then
    write_launch_agent_files
  fi

  new_ver="$(get_llama_version_string "${LOCAL_BIN}/llama-server")"

  if [[ "$SKIP_DOWNLOAD" -eq 0 ]]; then
    download_model || true
  else
    if [[ "$MODE_UPDATE" -eq 1 ]]; then
      info "Update: model stays untouched (still in ${MODELS_DIR})"
    else
      info "Skipping model download (--skip-download)"
    fi
    model_is_valid || warn "Model missing: ${MODEL_PATH}"
  fi

  echo ""
  if [[ "$MODE_UPDATE" -eq 1 ]]; then
    ok "Update complete!"
    echo -e "  ${YELLOW}Before:${NC}  ${old_ver}"
    echo -e "  ${GREEN}Now:${NC}     ${new_ver}  (${bundle_name})"
  else
    ok "Installation complete!"
    echo -e "  Version:   ${new_ver}"
  fi
  echo -e "  Binaries:    ${LOCAL_BIN}"
  echo -e "  Libraries:   ${LOCAL_LIB}"
  echo -e "  Models:      ${MODELS_DIR}"
  echo ""

  save_config
  echo ""
  print_uninstall_info

  if [[ "$INSTALL_AGENT" -eq 1 ]]; then
    bootstrap_launch_agent
    return 0
  fi
  if [[ "$AGENT_WAS_LOADED" -eq 1 ]]; then
    resume_launch_agent
    return 0
  fi

  if [[ "$SKIP_SERVER" -eq 0 ]]; then
    if model_is_valid; then
      start_server
    else
      info "Server not started: model is missing or download was skipped."
      info "To start, download a model or run: ./install-llama.sh --model ${DEFAULT_PRESET}"
    fi
  else
    info "Start manually:"
    echo "  llama-server -m \"${MODEL_PATH}\" -c ${CONTEXT} --port ${PORT} --host ${HOST}"
    info "Or auto-start: ./install-llama.sh --install-agent"
    echo ""
    print_test_instructions "127.0.0.1"
  fi
}

# ── Entry point ────────────────────────────────────────────────────────────────
if [[ "$MODE_CHECK_UPDATE" -eq 1 ]]; then
  echo ""
  echo -e "${BLUE}  llama.cpp — update check (GitHub)${NC}"
  echo ""
  installed="$(get_installed_build_number)"
  [[ "$installed" != "0" ]] && echo -e "  Installed: b${installed}"
  check_github_update || true
  echo ""
  exit 0
fi

if [[ "$MODE_DOWNLOAD_UPDATE" -eq 1 ]]; then
  echo ""
  echo -e "${BLUE}  llama.cpp — downloading from GitHub${NC}"
  echo ""
  download_github_update
  exit 0
fi

if [[ "$MODE_UPGRADE" -eq 1 ]]; then
  echo ""
  echo -e "${BLUE}  llama.cpp — full upgrade${NC}"
  echo ""
  download_github_update
  MODE_UPDATE=1
  SKIP_DOWNLOAD=1
  SKIP_SERVER=1
  [[ -f "$LAUNCH_AGENT_PLIST" ]] && INSTALL_AGENT=1
  RUN_MAIN=1
  main "$@"
  exit 0
fi

if [[ "$MODE_ROLLBACK" -eq 1 ]]; then
  rollback_build
  exit 0
fi

if [[ "$MODE_STATUS" -eq 1 ]]; then
  show_status
  exit 0
fi

if [[ "$UNINSTALL_AGENT" -eq 1 ]]; then
  uninstall_launch_agent
  exit 0
fi

if [[ "$INSTALL_AGENT" -eq 1 && "$RUN_MAIN" -eq 0 ]]; then
  load_config
  resolve_model_selection
  install_launch_agent
  exit 0
fi

if [[ "$RUN_MAIN" -eq 1 ]]; then
  main "$@"
fi
