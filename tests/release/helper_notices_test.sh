#!/usr/bin/env bash
# Tests of .github/scripts/helper_notices.sh with stand-ins for the generator's
# script and for the WiX Toolset: no network, no cargo, no Windows.
# Run: bash tests/release/helper_notices_test.sh
# Each case records the generator's call in a file of its own, in a directory
# that the system's temporary folder keeps.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
passed=0
failed=0

result() { # name, status
  if [ "$2" -eq 0 ]; then
    passed=$((passed + 1))
    echo "ok   $1"
  else
    failed=$((failed + 1))
    echo "FAIL $1"
  fi
}

called() { # name, record, text the call holds
  local status=0
  grep -qF -- "$3" "$WORK/$2" 2>/dev/null || status=1
  result "$1" "$status"
}

mkdir -p "$WORK/helper/.github/scripts" "$WORK/helper/wix"
cp "$ROOT/.github/scripts/helper_notices.sh" "$WORK/helper/.github/scripts/"
cp "$ROOT/Cargo.toml" "$WORK/helper/"
cat >"$WORK/helper/.github/scripts/third_party_notices.sh" <<'S'
printf '%s ' "$PWD:" "$@" >"$RECORD"
S
cat >"$WORK/helper/wix/toolset.sh" <<'S'
[ -z "${NO_WIX:-}" ] || exit 1
echo 3.14.1
S
S="$WORK/helper/.github/scripts/helper_notices.sh"
version="$(awk '$1 == "version" { gsub("\"", "", $3); print $3; exit }' "$ROOT/Cargo.toml")"

(cd / && RECORD="$WORK/macos" bash "$S" macos)
called "macOS: one file for both architectures" macos \
  "generate edamame_helper $version universal-apple-darwin --target x86_64-apple-darwin --target aarch64-apple-darwin"
called "the product has its name" macos "--product EDAMAME Helper"
called "it runs in the helper's checkout" macos "$(cd "$WORK/helper" && pwd): generate"

RECORD="$WORK/windows" bash "$S" windows
called "Windows: the C runtime and the toolset of the installer" windows \
  "generate edamame_helper $version x86_64-pc-windows-msvc --target x86_64-pc-windows-msvc --with msvc-runtime --with wix3=3.14.1"

status=0
if RECORD="$WORK/no-wix" NO_WIX=1 bash "$S" windows || [ -f "$WORK/no-wix" ]; then status=1; fi
result "no notices without the toolset" "$status"
status=0
if RECORD="$WORK/linux" bash "$S" linux 2>/dev/null || [ -f "$WORK/linux" ]; then status=1; fi
result "a platform without a helper package is refused" "$status"

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
