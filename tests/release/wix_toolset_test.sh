#!/usr/bin/env bash
# Tests of wix/toolset.sh with a stand-in light.exe and choco: no network, no
# Windows. Run: bash tests/release/wix_toolset_test.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/wix/toolset.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
passed=0
failed=0

ok() { passed=$((passed + 1)); echo "ok   $1"; }
ko() { failed=$((failed + 1)); echo "FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else ko "$1 (output: $(cat "$WORK/out" "$WORK/err" 2>/dev/null))"; fi; }

toolset() { # directory version
  mkdir -p "$1/bin"
  printf '#!/bin/sh\nprintf "Windows Installer XML Toolset Linker version %s\\r\\nCopyright (c) .NET Foundation\\r\\n"\n' "$2" >"$1/bin/light.exe"
  chmod +x "$1/bin/light.exe"
}

mkdir -p "$WORK/bin"
cat >"$WORK/bin/choco" <<'S'
#!/bin/sh
echo "$*" >>"$CHOCO_LOG"
echo "Chocolatey output"
[ -z "${CHOCO_GIVES:-}" ] || cp -R "$CHOCO_GIVES/." "$WIX3_ROOT/"
S
printf '#!/bin/sh\necho "W:$2"\n' >"$WORK/bin/cygpath"
chmod +x "$WORK/bin/choco" "$WORK/bin/cygpath"

run() { # variables...
  : >"$WORK/choco.log"
  : >"$WORK/env"
  mkdir -p "$WORK/installed"
  env -i PATH="$WORK/bin:/usr/bin:/bin" CHOCO_LOG="$WORK/choco.log" GITHUB_ENV="$WORK/env" \
    WIX3_ROOT="$WORK/installed" "$@" bash "$SCRIPT" >"$WORK/out" 2>"$WORK/err"
  # shellcheck disable=SC2034 # read by check
  rc=$?
}

toolset "$WORK/good" 3.14.1.8722
toolset "$WORK/old" 3.11.2.4516

run WIX="$WORK/good"
check "the installed version is printed, alone" '[ $rc -eq 0 ] && [ "$(cat "$WORK/out")" = "3.14.1" ]'
check "nothing is installed when the version is there" '[ ! -s "$WORK/choco.log" ]'

run WIX="$WORK/old"
check "another version stops the job" '[ $rc -ne 0 ] && grep -q "3.11.2" "$WORK/err" && [ ! -s "$WORK/out" ]'

run CHOCO_GIVES="$WORK/good"
check "a machine without WiX gets the fixed version" '[ $rc -eq 0 ] && [ "$(cat "$WORK/out")" = "3.14.1" ]'
check "the package version is named" 'grep -q "install wixtoolset --version 3\.14\.1\.[0-9]* --yes" "$WORK/choco.log"'
check "the next steps find it" 'grep -qx "WIX=W:$WORK/installed" "$WORK/env"'
rm -rf "${WORK:?}/installed"

run
check "an installation that gave nothing stops the job" '[ $rc -ne 0 ] && grep -q "is not installed" "$WORK/err"'

# The MSI's file is the one the notices script writes, and it is installed.
wxs="$ROOT/wix/main.wxs"
python3 -I - "$wxs" >"$WORK/out" 2>"$WORK/err" <<'P'
import sys
import xml.etree.ElementTree as tree

ns = {"w": "http://schemas.microsoft.com/wix/2006/wi"}
root = tree.parse(sys.argv[1]).getroot()
files = {c.get("Id"): f.get("Source") for c in root.iterfind(".//w:Component", ns) for f in c.iterfind("w:File", ns)}
used = {r.get("Id") for r in root.iterfind(".//w:Feature//w:ComponentRef", ns)}
held = [c for c, source in files.items() if source == "target\\notices\\third-party-notices.txt"]
sys.exit(0 if len(held) == 1 and held[0] in used and set(files) == used else f"components {files}, used {used}")
P
notices=$?
check "the MSI installs the third-party notices" "[ $notices -eq 0 ]"

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
