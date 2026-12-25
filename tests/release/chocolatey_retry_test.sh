#!/bin/bash
#
# chocolatey/publish.ps1 -Mode Retry and the staged rollout of the desktop
# app (2.4.0), offline: tests/release/chocolatey_retry_tests.ps1 under pwsh
# (preinstalled on the release_scripts.yml runner; set PWSH elsewhere).

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PWSH="${PWSH:-pwsh}"
if ! command -v "$PWSH" > /dev/null 2>&1; then
  echo "FAIL: pwsh not found (set PWSH): the Chocolatey retry tests did not run" >&2
  exit 1
fi
exec "$PWSH" -NoProfile -File "${HERE}/chocolatey_retry_tests.ps1" "$@"
