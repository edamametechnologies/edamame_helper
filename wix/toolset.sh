#!/usr/bin/env bash
# The WiX Toolset 3 that builds the helper's MSI: one fixed version.
#
# Usage: wix/toolset.sh
#   Installs the version below with Chocolatey when it is not there, checks that
#   the toolset `cargo wix` will use is that version, and prints it. The MSI
#   contains the toolset's dialogs and installer actions, so the third-party
#   notices name this version too (--with wix3=<version>).
#
# Every job that runs `cargo wix` calls it first, through
# .github/scripts/helper_notices.sh. Git Bash on Windows.
set -euo pipefail

VERSION="3.14.1"
PACKAGE="3.14.1.20250415"

# cargo-wix looks in %WIX% first. The variable is the machine's, so a shell that
# was started before the installation does not have it yet.
root="${WIX:-}"
if [ -z "$root" ] || [ ! -f "$root/bin/light.exe" ]; then
  choco install wixtoolset --version "$PACKAGE" --yes --no-progress >&2
  root="${WIX3_ROOT:-/c/Program Files (x86)/WiX Toolset v${VERSION%.*}}"
  if [ -n "${GITHUB_ENV:-}" ]; then
    echo "WIX=$(cygpath -w "$root")" >>"$GITHUB_ENV"
  fi
fi

if [ ! -f "$root/bin/light.exe" ]; then
  echo "ERROR: no light.exe under $root/bin: WiX Toolset $VERSION is not installed" >&2
  exit 1
fi
found="$("$root/bin/light.exe" "-?" | tr -d '\r' | sed -n 's/.*Toolset Linker version \([0-9]*\.[0-9]*\.[0-9]*\).*/\1/p' | head -n 1 || true)"
if [ "$found" != "$VERSION" ]; then
  echo "ERROR: the WiX Toolset in $root is version '${found:-unknown}', the MSI is built with $VERSION" >&2
  echo "Install it with: choco install wixtoolset --version $PACKAGE --yes --force --allow-downgrade" >&2
  exit 1
fi
echo "$VERSION"
