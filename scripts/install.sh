#!/usr/bin/env bash
# Installs the sonda release the `version` input names, for this runner's
# platform, from the official GitHub release only.
#
# What it checks, in order: the version is `latest` or X.Y.Z (and at least
# the oldest release the action supports), the platform has a release
# binary, the binary is listed exactly once in the release's SHA256SUMS and
# matches it, and (with `gh` and a token) its build attestation says
# lvaoliveira/sonda's release workflow built it. Only then is it installed,
# into the runner's temp directory, and only then does it run: `--version`
# must report the version asked for.
#
# Never runs the release's install.sh or anything else it downloads, never
# falls back to building from source, never touches system directories.
#
# Inputs (environment):
#   INPUT_VERSION              latest | X.Y.Z | vX.Y.Z
#   INPUT_VERIFY_ATTESTATION   true | false
#   GH_TOKEN                   for gh attestation verify (the `token` input)
#   SONDA_RELEASES_URL         the releases page, for tests and mirrors
#                              (default https://github.com/lvaoliveira/sonda/releases)
# Outputs: version, sonda (the binary's path). The binary's directory is
# added to GITHUB_PATH, so later steps can run `sonda` too.
set -euo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

repo=lvaoliveira/sonda
releases_url=${SONDA_RELEASES_URL:-https://github.com/$repo/releases}
# The release this action was built and tested against; earlier ones lack
# --cache, which the SARIF run relies on.
min_version=0.4.0

# HTTPS only (TLS 1.2 or later). file:// serves the tests' fake releases,
# and plain http only to this machine, for the test of `latest`.
fetch() { # URL OUT
  local protocols='=https,file'
  case $releases_url in http://127.0.0.1[:/]* | http://localhost[:/]*) protocols='=https,file,http' ;; esac
  curl --proto "$protocols" --tlsv1.2 -fsSL --retry 3 --retry-delay 2 -o "$2" "$1"
}

# The latest release's version, from where /releases/latest redirects:
# no API call, so no rate limit shared with everything else on the runner.
# Sets $version. (These functions set variables rather than print them:
# die's message must reach the log, which $(...) would swallow.)
resolve_latest_version() {
  local url
  url=$(curl --proto '=https,http' --tlsv1.2 -fsSL --retry 3 --retry-delay 2 -o /dev/null -w '%{url_effective}' "$releases_url/latest") ||
    die "couldn't reach $releases_url/latest to find the latest sonda release; pin one with the 'version' input"
  case $url in
    */releases/tag/v*) version=${url##*/releases/tag/v} ;;
    *) die "couldn't tell the latest release from $url" ;;
  esac
}

# X.Y.Z, with an optional pre-release suffix, and nothing else: it becomes
# part of a URL and a file name.
check_version_syntax() { # VERSION
  if ! [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; then
    die "input 'version' must be 'latest' or a release version such as $min_version, not '$1'"
  fi
}

# Numerically, on X.Y.Z; a pre-release counts as its version.
at_least() { # VERSION MIN
  local v=${1%%-*} m=${2%%-*} i a b
  for i in 1 2 3; do
    a=$(echo "$v" | cut -d. -f"$i")
    b=$(echo "$m" | cut -d. -f"$i")
    if [ "$a" -gt "$b" ]; then return 0; fi
    if [ "$a" -lt "$b" ]; then return 1; fi
  done
  return 0
}

# The release's name for this runner, in $platform: GitHub sets RUNNER_OS
# and RUNNER_ARCH on every runner; uname fills in for a local run.
detect_platform() {
  local os=${RUNNER_OS:-$(uname -s)} arch=${RUNNER_ARCH:-$(uname -m)}
  case "$os-$arch" in
    Linux-X64 | Linux-x86_64) platform=x86_64-linux ;;
    Linux-ARM64 | Linux-aarch64 | Linux-arm64) platform=aarch64-linux ;;
    macOS-ARM64 | Darwin-arm64 | Darwin-aarch64) platform=aarch64-macos ;;
    Windows-X64 | MINGW64_NT*-x86_64 | MSYS_NT*-x86_64) platform=x86_64-windows ;;
    macOS-X64 | Darwin-x86_64)
      die "sonda has no release binary for Intel macOS ($os/$arch): use an Apple Silicon runner (macos-latest) or a Linux runner"
      ;;
    *)
      die "sonda has no release binary for $os/$arch: releases cover Linux (x86_64, arm64), macOS (Apple Silicon) and Windows (x86_64)"
      ;;
  esac
}

sha256_of() { # FILE
  if command -v sha256sum > /dev/null 2>&1; then
    sha256sum < "$1" | cut -d' ' -f1
  elif command -v shasum > /dev/null 2>&1; then
    shasum -a 256 < "$1" | cut -d' ' -f1
  else
    die "needs sha256sum or shasum to check the download"
  fi
}

# Exactly the file's own line, in the release's two-space form; its
# checksum in $expected.
find_sums_line() { # SUMS NAME
  local pattern lines
  pattern="^[0-9a-f]\{64\}  $(printf '%s\n' "$2" | sed 's/\./\\./g')\$"
  lines=$(grep -c "$pattern" "$1" || true)
  case $lines in
    1) expected=$(grep "$pattern" "$1" | cut -d' ' -f1) ;;
    0) die "release v$version has no binary for $platform ($2 isn't in its SHA256SUMS)" ;;
    *) die "$2 is listed $lines times in SHA256SUMS, not once: not installed" ;;
  esac
}

# gh exits 4 when it has no account: then the check is skipped, as
# without gh; any other failure means the attestation doesn't verify.
verify_attestation() { # FILE
  if ! is_true verify-attestation "${INPUT_VERIFY_ATTESTATION:-true}"; then
    say "attestation not checked (verify-attestation: false)"
    return
  fi
  if ! command -v gh > /dev/null 2>&1; then
    notice "sonda's build attestation wasn't checked: this runner has no gh. The checksum was."
    return
  fi
  local status=0 log="$tmp/attestation.log"
  gh attestation verify "$1" --repo "$repo" > "$log" 2>&1 || status=$?
  case $status in
    0) say "attestation OK: built by $repo's release workflow" ;;
    4) notice "sonda's build attestation wasn't checked: gh has no token (pass the 'token' input). The checksum was." ;;
    *)
      cat "$log"
      die "sonda-$version-$platform's build attestation doesn't verify against $repo: not installed"
      ;;
  esac
}

main() {
  version=${INPUT_VERSION:-latest}
  version=${version#v}
  if [ "$version" = latest ]; then
    resolve_latest_version
    say "latest release: $version"
  fi
  check_version_syntax "$version"
  at_least "$version" "$min_version" ||
    die "this action needs sonda $min_version or later; '$version' was asked for"
  detect_platform

  local ext=''
  case $platform in *-windows) ext=.exe ;; esac
  local name="sonda-$version-$platform$ext"
  local base="$releases_url/download/v$version"

  tmp=$(mktemp -d "$(work_root)/sonda-download.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT

  echo "::group::Install sonda $version ($platform)"
  fetch "$base/SHA256SUMS" "$tmp/SHA256SUMS" ||
    die "couldn't download $base/SHA256SUMS: is there a sonda release v$version?"
  local actual
  find_sums_line "$tmp/SHA256SUMS" "$name"
  say "downloading $base/$name"
  fetch "$base/$name" "$tmp/$name" || die "couldn't download $base/$name"
  actual=$(sha256_of "$tmp/$name")
  [ "$actual" = "$expected" ] || die "$name doesn't match its line in SHA256SUMS: not installed"
  say "checksum OK"
  verify_attestation "$tmp/$name"

  # Its own directory, so GITHUB_PATH adds nothing else.
  local dir
  dir="$(work_root)/sonda-action/bin"
  mkdir -p "$dir"
  local bin="$dir/sonda$ext"
  cp "$tmp/$name" "$bin.new"
  chmod 755 "$bin.new"
  mv -f "$bin.new" "$bin"

  local reported
  reported=$("$bin" --version) || die "sonda $version installed in $dir, but it doesn't run on this runner"
  [ "$reported" = "sonda $version" ] ||
    die "the binary reports '$reported', not 'sonda $version': not used"
  say "installed $reported in $dir"
  echo "::endgroup::"

  if [ -n "${GITHUB_PATH:-}" ]; then native_path "$dir" >> "$GITHUB_PATH"; fi
  output version "$version"
  output sonda "$(native_path "$bin")"
}

main "$@"
