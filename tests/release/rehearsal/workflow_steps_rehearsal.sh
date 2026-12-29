#!/usr/bin/env bash
# Rehearsal of the uploads of release_macos.yml and release_windows.yml to the
# download bucket, each run from the workflow's own text (ci/workflow_step.py)
# with the real aws against a local S3 (ci/rehearsal_common.sh).
#
#   bash tests/release/rehearsal/workflow_steps_rehearsal.sh
#
# Needs aws, openssl, python3 with PyYAML, curl.
set -uo pipefail
# shellcheck source=ci/rehearsal_common.sh
. "$(cd "$(dirname "$0")/../../.." && pwd)/ci/rehearsal_common.sh"
need aws openssl python3 curl shasum sha256sum

start_s3 edamame-helper
export RUNNER_TEMP="$WORK/runner" STEPS_ASSET_CHECK_OUTPUTS_EXISTS=true
mkdir -p "$RUNNER_TEMP/published" "$WORK/checkout"
printf '[package]\nversion = "9.9.9"\n' > "$WORK/checkout/Cargo.toml"
cd "$WORK/checkout" || exit 1

for spec in "release_macos.yml macos edamame-helper-macos-9.9.9.pkg" \
            "release_windows.yml windows edamame-helper-windows-9.9.9.msi"; do
    read -r workflow platform name <<< "$spec"
    # Larger than 8 MB: the aws command then uploads in parts.
    { echo "$name"; dd if=/dev/zero bs=1048576 count=9 2>/dev/null; } > "$RUNNER_TEMP/published/$name"
    step "$workflow" "Upload helper to AWS"
    succeeded "$workflow: the upload"
    is "$workflow: anybody reads the installer" "$(public edamame-helper "$platform/$name")" 200
    curl -sS -o "$WORK/$name" "https://edamame-helper.s3.eu-west-1.amazonaws.com/$platform/$name"
    curl -sS -o "$WORK/$name.sha256" "https://edamame-helper.s3.eu-west-1.amazonaws.com/$platform/$name.sha256"
    check "$workflow: the .sha256 beside it is the installer's" sh -c 'cd "$1" && sha256sum -c "$2.sha256" >/dev/null' sh "$WORK" "$name"
done
check "nothing was refused to the publishing account" never_requested '^publisher .* AccessDenied'

finish
