#!/bin/bash
# End-to-end tests of install-llama.sh: update, automatic restore, --rollback,
# process safety and checksums. Uses a fake llama.cpp build in a temp HOME;
# launchctl and curl are replaced, so nothing on this Mac is touched.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
TMP="$(cd -P "$(mktemp -d)" && pwd)"
PIDS=""
trap '[[ -n "$PIDS" ]] && kill -9 $PIDS 2>/dev/null; rm -rf "$TMP"' EXIT
export HOME="$TMP/home" SHELL=/bin/zsh
unset HF_TOKEN
APP="$TMP/app"; SHIM="$TMP/shim"
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.config/llama" "$HOME/models" "$APP" "$SHIM"
PREV="$HOME/Library/Application Support/LlamaMate/previous-llama"
FAILED=0
ok() { echo "ok    $1"; }
bad() { echo "FAIL  $1"; [[ -n "${2:-}" ]] && echo "$2" | sed 's/^/      /'; FAILED=1; }
is() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "got: $2 / want: $3"; fi; }
has() { if [[ "$2" == *"$3"* ]]; then ok "$1"; else bad "$1" "$2"; fi; }

# launchctl: "loaded" is a file. curl: serves files from $TMP/www by basename.
cat > "$SHIM/launchctl" <<H
#!/bin/bash
echo "\$1" >> "$TMP/launchctl.log"
case "\$1" in
  print) [[ -f "$TMP/loaded" ]] ;;
  bootout) rm -f "$TMP/loaded" ;;
  bootstrap) touch "$TMP/loaded" ;;
esac
H
cat > "$SHIM/curl" <<H
#!/bin/bash
out=""; url=""; head=0
while [[ \$# -gt 0 ]]; do
  case "\$1" in -o) out="\$2"; shift ;; -sI) head=1 ;; http*) url="\$1" ;; esac; shift
done
f="$TMP/www/\$(basename "\${url%%\\?*}")"
[[ \$head -eq 1 ]] && { cat "\$f.head" 2>/dev/null; exit 0; }
[[ -f "\$f" ]] || exit 22
if [[ -n "\$out" ]]; then cp "\$f" "\$out"; else cat "\$f"; fi
H
chmod +x "$SHIM"/*
export PATH="$SHIM:$PATH"
mkdir -p "$TMP/www"

# A build: llama-server prints its version, or sleeps/listens when asked.
cat > "$TMP/s.c" <<'C'
#include <arpa/inet.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
int main(int c, char **v) {
  if (c > 2 && !strcmp(v[1], "listen")) {
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {0};
    a.sin_family = AF_INET; a.sin_port = htons(atoi(v[2])); a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 1)) return 2;
    pause();
  }
  if (c > 1 && !strcmp(v[1], "--version")) { fprintf(stderr, "version: 1.0 (build %d, commit x)\n", BUILD); return BROKEN; }
  return 0;
}
C
echo 'int x;' > "$TMP/l.c"
build() {  # dir, build number, exit code of --version
  mkdir -p "$1"
  cc -DBUILD="$2" -DBROKEN="$3" -o "$1/llama-server" "$TMP/s.c"
  cp "$1/llama-server" "$1/llama-cli"
  cc -dynamiclib -o "$1/libllama.dylib" "$TMP/l.c"
  echo "$2" > "$1/llama-only-$2"
}
installed() { DYLD_LIBRARY_PATH="$HOME/.local/lib" "$HOME/.local/bin/llama-server" --version 2>&1 | grep -oE 'build [0-9]+'; }
run() { OUT="$(/bin/bash "$APP/install-llama.sh" "$@" 2>&1)"; RC=$?; }

cp "$ROOT/install-llama.sh" "$ROOT/llamamate/Resources/llama-server-start.sh" "$APP/"
printf 'GGUF1234' > "$HOME/models/m.gguf"
PORT_T=$((20000 + RANDOM % 20000))
printf 'MODEL_FILE="m.gguf"\nPORT="%s"\n' "$PORT_T" > "$HOME/.config/llama/server.conf"

# ── First install and update ────────────────────────────────────────────────
build "$APP/llama-b1001" 1001 0
run --install-only
is "first install: exit code" "$RC" 0; is "first install: build" "$(installed)" "build 1001"
echo edited > "$HOME/.local/bin/llama-server-start.sh.user-1"

touch "$HOME/Library/LaunchAgents/com.llama.cpp.server.plist" "$TMP/loaded"
"$HOME/.local/bin/llama-server" listen "$PORT_T" & OURS=$!; PIDS="$PIDS $OURS"
build "$APP/llama-b1002" 1002 0
run --update --skip-server
is "update: exit code" "$RC" 0; is "update: build" "$(installed)" "build 1002"
[[ ! -e "$HOME/.local/bin/llama-only-1001" ]] && ok "update: old files removed" || bad "update: old files removed"
[[ -x "$PREV/bin/llama-server" ]] && ok "update: previous build kept" || bad "update: previous build kept"
[[ -e "$HOME/.local/bin/llama-server-start.sh.user-1" ]] && ok "update: user's start script backup kept" || bad "update: user's start script backup kept"
kill -0 "$OURS" 2>/dev/null && bad "update: our running server stopped" || ok "update: our running server stopped"
[[ -f "$TMP/loaded" ]] && ok "update: LaunchAgent loaded again" || bad "update: LaunchAgent loaded again" "$OUT"

# ── A new build that does not start changes nothing ─────────────────────────
: > "$TMP/launchctl.log"
build "$APP/llama-b1003" 1003 1
run --update --skip-server
[[ "$RC" -ne 0 ]] && ok "broken build: reported" || bad "broken build: reported" "$OUT"
is "broken build: old one stays" "$(installed)" "build 1002"
grep -q bootout "$TMP/launchctl.log" && bad "broken build: server not stopped" || ok "broken build: server not stopped"
rm -rf "$APP/llama-b1003"

# ── Failure after the swap restores the old build ───────────────────────────
build "$APP/llama-b1004" 1004 0
sed 's/^verify_install() {/verify_install() { die "simulated";/' "$ROOT/install-llama.sh" > "$APP/install-llama.sh"
run --update --skip-server
[[ "$RC" -ne 0 ]] && ok "failed update: reported" || bad "failed update: reported" "$OUT"
is "failed update: old build restored" "$(installed)" "build 1002"
[[ ! -e "$HOME/.local/bin/llama-only-1004" ]] && ok "failed update: new files removed" || bad "failed update: new files removed"
[[ -f "$TMP/loaded" ]] && ok "failed update: LaunchAgent loaded again" || bad "failed update: LaunchAgent loaded again"
is "failed update: earlier previous build kept" "$("$PREV/bin/llama-server" --version 2>&1 | grep -oE 'build [0-9]+')" "build 1001"

# Backup interrupted half-way: files not moved yet must survive.
sed 's/^  build_files "$LOCAL_BIN" "$LOCAL_LIB" | while IFS= read -r f; do$/  mv "$LOCAL_BIN\/llama-cli" "${PREVIOUS_DIR}.new\/bin\/"; die "simulated";&/' "$ROOT/install-llama.sh" > "$APP/install-llama.sh"
grep -q 'die "simulated"' "$APP/install-llama.sh" || bad "test setup: interrupted backup"
run --update --skip-server
is "interrupted backup: build intact" "$(installed)" "build 1002"
[[ -x "$HOME/.local/bin/llama-cli" && -e "$HOME/.local/lib/libllama.dylib" ]] && ok "interrupted backup: all files in place" || bad "interrupted backup: all files in place" "$OUT"
cp "$ROOT/install-llama.sh" "$APP/"; rm -rf "$APP"/llama-b1004

# ── --rollback ──────────────────────────────────────────────────────────────
run --rollback
is "rollback: exit code" "$RC" 0; is "rollback: previous build" "$(installed)" "build 1001"
run --rollback
is "rollback again: newer build" "$(installed)" "build 1002"

# ── Other programs are left alone ───────────────────────────────────────────
mkdir -p "$TMP/other"; cp "$HOME/.local/bin/llama-server" "$TMP/other/llama-server"
"$TMP/other/llama-server" listen "$PORT_T" & OTHER=$!; PIDS="$PIDS $OTHER"
sleep 1
run --install-agent --install-only
kill -0 "$OTHER" 2>/dev/null && ok "port in use: other program left running" || bad "port in use: other program left running"
has "port in use: user is told" "$OUT" "used by another program: llama-server (PID ${OTHER})"

# ── Checksums of downloads ──────────────────────────────────────────────────
ARCH=arm64; [[ "$(uname -m)" == x86_64 ]] && ARCH=x64
ASSET="llama-b1005-bin-macos-$ARCH.tar.gz"
build "$TMP/pkg/llama-b1005" 1005 0
tar -czf "$TMP/www/$ASSET" -C "$TMP/pkg" llama-b1005
GOOD="$(shasum -a 256 "$TMP/www/$ASSET" | awk '{print $1}')"
release() { printf '{"tag_name":"b1005","assets":[{"name":"x","digest":"sha256:00"},\n{"name":"%s","uploader":{"login":"a"},"digest":"sha256:%s"}]}' "$ASSET" "$1" > "$TMP/www/b1005"; }
printf '[{"tag_name":"b1005","assets":[{"name":"%s"}]}]' "$ASSET" > "$TMP/www/releases"
release "$(printf '0%.0s' $(seq 64))"
run --upgrade
[[ "$RC" -ne 0 ]] && has "llama.cpp: bad checksum rejected" "$OUT" "Checksum mismatch" || bad "llama.cpp: bad checksum rejected" "$OUT"
is "llama.cpp: bad checksum changes nothing" "$(installed)" "build 1002"
ls "$APP"/*.tar.gz* >/dev/null 2>&1 && bad "llama.cpp: bad download deleted" || ok "llama.cpp: bad download deleted"
release "$GOOD"
run --upgrade
is "llama.cpp: good checksum installs" "$(installed)" "build 1005"

printf 'GGUFmodel' > "$TMP/www/n.gguf"
model() { printf 'HTTP/2 302\r\nx-linked-etag: "%s"\r\n' "$1" > "$TMP/www/n.gguf.head"; }
model "$(printf 'a%.0s' $(seq 64))"
run --model-repo o/r --model-file n.gguf --skip-server
has "model: bad checksum rejected" "$OUT" "Checksum mismatch"
[[ ! -e "$HOME/models/n.gguf" && ! -e "$HOME/models/n.gguf.download" ]] && ok "model: bad checksum deleted" || bad "model: bad checksum deleted" "$OUT"

model "$(shasum -a 256 "$TMP/www/n.gguf" | awk '{print $1}')"
run --model-repo o/r --model-file n.gguf --skip-server
[[ -f "$HOME/models/n.gguf" ]] && ok "model: good checksum kept" || bad "model: good checksum kept" "$OUT"

[[ "$FAILED" -eq 0 ]] && echo "all update checks passed"
exit "$FAILED"
