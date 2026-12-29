#!/usr/bin/env bash
# The third-party notices and the SBOM of the helper that a platform's package
# contains (third_party_notices.sh says what is written under target/notices).
#
# Usage: helper_notices.sh <macos|windows>   (from any directory)
#
# Every job that packages the helper runs it before the build: this
# repository's release and test workflows, its Makefile, and the workflows that
# build the application's installers. The targets are the ones the package is
# built for.
set -euo pipefail

cd "$(dirname "$0")/../.."

case "${1:-}" in
  # A universal binary: two targets, one list.
  macos) options=(universal-apple-darwin --target x86_64-apple-darwin --target aarch64-apple-darwin) ;;
  # The binary links the C runtime statically (.cargo/config.toml), and the MSI
  # contains the dialogs and the installer actions of the WiX Toolset, which is
  # installed here when it is missing.
  windows)
    toolset="$(bash wix/toolset.sh)"
    options=(x86_64-pc-windows-msvc --target x86_64-pc-windows-msvc --with msvc-runtime --with "wix3=$toolset")
    ;;
  *)
    echo "Usage: helper_notices.sh <macos|windows>" >&2
    exit 2
    ;;
esac

version="$(sed -n 's/^version = "\([^"]*\)".*/\1/p' Cargo.toml | head -n 1)"
bash .github/scripts/third_party_notices.sh generate edamame_helper "$version" "${options[@]}" --product "EDAMAME Helper"
