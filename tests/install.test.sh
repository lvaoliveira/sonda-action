#!/usr/bin/env bash
# scripts/install.sh against fake releases on disk (SONDA_RELEASES_URL as a
# file:// URL), so nothing here needs the network. The `latest` redirect is
# tried against a local HTTP server when python3 is there.
# shellcheck source=tests/helpers.sh
. "$(dirname "$0")/helpers.sh"
script="$scripts/install.sh"
mkdir -p "$tmp/runner_temp"

# This machine's platform, as install.sh works it out.
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) platform=x86_64-linux ;;
  Linux-aarch64 | Linux-arm64) platform=aarch64-linux ;;
  Darwin-arm64) platform=aarch64-macos ;;
  MINGW64_NT*-x86_64 | MSYS_NT*-x86_64) platform=x86_64-windows ;;
  *) echo "install.test: no release binary for this machine; skipping" >&2; exit 0 ;;
esac
ext=''; case $platform in *-windows) ext=.exe ;; esac

sum() { # FILE: its SHA256SUMS line
  local h
  if command -v sha256sum > /dev/null; then h=$(sha256sum < "$1"); else h=$(shasum -a 256 < "$1"); fi
  printf '%s  %s\n' "${h%% *}" "$(basename "$1")"
}
# A fake release VERSION for PLATFORM whose "binary" prints a version
# (REPORTS, default its own), with SHA256SUMS as MODE makes it: good,
# tampered, missing (binary not listed), twice (listed twice), nosums.
release() { # VERSION MODE [PLATFORM] [REPORTS]
  local dir="$tmp/releases/download/v$1" p=${3:-$platform} e='' bin
  case $p in *-windows) e=.exe ;; esac
  rm -rf "$dir" && mkdir -p "$dir"
  bin="$dir/sonda-$1-$p$e"
  printf '#!/bin/sh\necho "sonda %s"\n' "${4:-$1}" > "$bin"
  case $2 in
    good) sum "$bin" > "$dir/SHA256SUMS" ;;
    tampered) sum "$bin" > "$dir/SHA256SUMS" && echo '# changed' >> "$bin" ;;
    missing) : > "$dir/SHA256SUMS" ;;
    twice) { sum "$bin"; sum "$bin"; } > "$dir/SHA256SUMS" ;;
    nosums) : ;;
  esac
}
install() { # [VAR=VALUE...]
  run_script "$script" SONDA_RELEASES_URL="$(file_url "$tmp/releases")" INPUT_VERIFY_ATTESTATION=false "$@"
}
installed_bin() { echo "$tmp/runner_temp/sonda-action/bin/sonda$ext"; }
installed() { [ -x "$(installed_bin)" ] && [ "$("$(installed_bin)" --version)" = "sonda $1" ]; }

release 9.9.1 good
install INPUT_VERSION=9.9.1
check "installs a checked release and reports it" all \
  status_is 0 -- installed 9.9.1 -- has "checksum OK" -- has "installed sonda 9.9.1" \
  -- output_is version 9.9.1 -- output_is sonda "$(native "$(installed_bin)")" \
  -- grep -qE 'sonda-action[/\\]bin' "$GITHUB_PATH" -- has "attestation not checked (verify-attestation: false)"

install INPUT_VERSION=v9.9.1
check "takes a leading v" all status_is 0 -- output_is version 9.9.1

rm -rf "$tmp/runner_temp/sonda-action"
release 9.9.2 good
install INPUT_VERSION=9.9.2
check "replaces an installed version" all status_is 0 -- installed 9.9.2

# shellcheck disable=SC2016  # the literal $(id) is the point
for bad in ../9.9.1 9.9 'x;y' '9.9.1; rm -rf /' '$(id)' 'latest/../x' '9.9.1 ' '9.9.1%0a'; do
  install INPUT_VERSION="$bad"
  check "refuses the version '$bad'" all status_is 2 -- has "::error::input 'version' must be 'latest' or a release version" -- lacks "downloading"
done

install INPUT_VERSION=0.3.0
check "refuses a release older than the action supports" all status_is 2 -- has "needs sonda 0.4.0 or later" -- lacks "downloading"
release 0.4.0-rc.1 good
install INPUT_VERSION=0.4.0-rc.1
check "a pre-release counts as its version" all status_is 0 -- output_is version 0.4.0-rc.1

install INPUT_VERSION=9.9.9
check "says when the release doesn't exist" all status_is 2 -- has "couldn't download" -- has "SHA256SUMS" -- has "is there a sonda release v9.9.9"

release 9.9.3 missing
install INPUT_VERSION=9.9.3
check "says when the release has no binary for the platform, before downloading it" all \
  status_is 2 -- has "no binary for $platform" -- lacks "downloading"

for mode in tampered twice; do
  rm -rf "$tmp/runner_temp/sonda-action"
  release 9.9.3 "$mode"
  install INPUT_VERSION=9.9.3
  check "refuses a $mode checksum, installing nothing" all \
    status_is 2 -- has "not installed" -- test ! -e "$(installed_bin)"
done

release 9.9.3 nosums
install INPUT_VERSION=9.9.3
check "refuses a release without SHA256SUMS" all status_is 2 -- has "couldn't download" -- lacks "checksum OK"

release 9.9.4 good "$platform" 9.9.3
install INPUT_VERSION=9.9.4
check "refuses a binary that reports another version" all status_is 2 -- has "reports 'sonda 9.9.3', not 'sonda 9.9.4'"

# Unsupported platforms are told before anything is downloaded.
install INPUT_VERSION=9.9.1 RUNNER_OS=macOS RUNNER_ARCH=X64
check "says Intel macOS has no binary" all status_is 2 -- has "Intel macOS" -- lacks "downloading"
install INPUT_VERSION=9.9.1 RUNNER_OS=Linux RUNNER_ARCH=ARM
check "says 32-bit ARM has no binary" all status_is 2 -- has "no release binary for Linux/ARM" -- lacks "downloading"
install INPUT_VERSION=9.9.1 RUNNER_OS=Windows RUNNER_ARCH=ARM64
check "says Windows on ARM has no binary" all status_is 2 -- has "no release binary for Windows/ARM64"

# Each supported runner maps to its release name (the fake binaries are
# shell scripts, so they run here whatever their name says).
for case in "Linux X64 x86_64-linux" "Linux ARM64 aarch64-linux" "macOS ARM64 aarch64-macos" "Windows X64 x86_64-windows"; do
  # shellcheck disable=SC2086  # split on purpose
  set -- $case
  release 9.9.5 good "$3"
  install INPUT_VERSION=9.9.5 RUNNER_OS="$1" RUNNER_ARCH="$2"
  check "$1/$2 installs sonda-9.9.5-$3" all status_is 0 -- has "downloading" -- has "sonda-9.9.5-$3"
done
rm -rf "$tmp/runner_temp/sonda-action"

# The attestation check: gh's exit statuses, with a fake gh on PATH.
mkdir -p "$tmp/fakegh"
fake_gh() { # STATUS
  printf '#!/bin/sh\necho "fake gh: $*"\nexit %s\n' "$1" > "$tmp/fakegh/gh"
  chmod +x "$tmp/fakegh/gh"
}
release 9.9.6 good
fake_gh 0
install INPUT_VERSION=9.9.6 INPUT_VERIFY_ATTESTATION=true PATH="$tmp/fakegh:$PATH"
check "a verified attestation is reported" all status_is 0 -- has "attestation OK" -- installed 9.9.6
fake_gh 4
install INPUT_VERSION=9.9.6 INPUT_VERIFY_ATTESTATION=true PATH="$tmp/fakegh:$PATH"
check "gh without a token skips the check with a notice" all status_is 0 -- has "::notice::" -- has "gh has no token"
fake_gh 1
rm -rf "$tmp/runner_temp/sonda-action"
install INPUT_VERSION=9.9.6 INPUT_VERIFY_ATTESTATION=true PATH="$tmp/fakegh:$PATH"
check "an attestation that doesn't verify installs nothing" all status_is 2 -- has "doesn't verify" -- test ! -e "$(installed_bin)"
# A PATH of only the tools the script uses, gh left out. Not on Windows:
# a symlinked bash can't find its DLLs there.
if command -v cygpath > /dev/null 2>&1; then
  echo "skipped: a runner without gh (Windows)"
else
  mkdir -p "$tmp/nogh"
  for t in bash sh curl grep sed cut mktemp cp mv chmod rm mkdir tr od date cat uname dirname basename head tail wc awk xargs env; do
    p=$(command -v "$t") && ln -sf "$p" "$tmp/nogh/$t"
  done
  command -v sha256sum > /dev/null && ln -sf "$(command -v sha256sum)" "$tmp/nogh/sha256sum"
  command -v shasum > /dev/null && ln -sf "$(command -v shasum)" "$tmp/nogh/shasum"
  install INPUT_VERSION=9.9.6 INPUT_VERIFY_ATTESTATION=true PATH="$tmp/nogh"
  check "a runner without gh skips the check with a notice" all status_is 0 -- has "this runner has no gh"
fi
install INPUT_VERSION=9.9.6 INPUT_VERIFY_ATTESTATION=maybe
check "a boolean input that isn't true or false is an error" all status_is 2 -- has "must be 'true' or 'false', not 'maybe'"

# `latest`: where /releases/latest redirects, from a local server.
if command -v python3 > /dev/null; then
  cat > "$tmp/redirect.py" <<'PY'
import http.server, os, sys, urllib.parse
root = sys.argv[1]
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=root, **k)
    def do_GET(self):
        if self.path == "/releases/latest":
            self.send_response(302); self.send_header("Location", "/releases/tag/v9.9.7"); self.end_headers(); return
        if self.path.startswith("/releases/tag/"):
            self.send_response(200); self.end_headers(); return
        self.path = self.path.replace("/releases/download/", "/download/", 1)
        return super().do_GET()
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
print(s.server_port, flush=True)
s.serve_forever()
PY
  release 9.9.7 good
  python3 -I "$tmp/redirect.py" "$tmp/releases" > "$tmp/port" 2> "$tmp/server.err" &
  server=$!
  for _ in $(seq 1 50); do [ -s "$tmp/port" ] && break; sleep 0.2; done
  [ -s "$tmp/port" ] || { echo "redirect server didn't start:" >&2; cat "$tmp/server.err" >&2; }
  port=$(cat "$tmp/port")
  run_script "$script" SONDA_RELEASES_URL="http://127.0.0.1:$port/releases" INPUT_VERIFY_ATTESTATION=false INPUT_VERSION=latest
  check "latest is the release /releases/latest redirects to" all status_is 0 -- has "latest release: 9.9.7" -- output_is version 9.9.7
  run_script "$script" SONDA_RELEASES_URL="http://127.0.0.1:$port/releases" INPUT_VERIFY_ATTESTATION=false
  check "the version input defaults to latest" all status_is 0 -- output_is version 9.9.7
  kill "$server" 2> /dev/null || true
  wait "$server" 2> /dev/null || true
else
  echo "skipped: latest (no python3 for the redirect server)"
fi

finish
