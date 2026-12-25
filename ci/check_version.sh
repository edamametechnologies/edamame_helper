#!/usr/bin/env bash
#
# The version check of a pull request into main
# (.github/workflows/check_version.y*ml): a pull request bumps the version.
# The head's version must be greater than the base's, compared as numbers
# (major, then minor, then patch). Advisory: the check is not one of the
# required checks of main's ruleset, so its result does not stop a merge or
# the merge queue; it tells the author and the reviewer. Byte-identical in
# edamame_app and edamame_helper (ci/test_check_version.sh tests it); the
# version file is the argument:
#
#   ci/check_version.sh .env         EDAMAME_VERSION=<x.y.z>       (edamame_app)
#   ci/check_version.sh Cargo.toml   [package] version = "<x.y.z>" (edamame_helper)
#
# Exempt from the bump: a pull request from a cascade/... branch of this
# repository, the branch the cascade tooling opens its pull requests from. A
# cascade moves locks and publishes changes already committed; the version is
# bumped by `make all_version` in a commit of its own, not by every cascade.
# A cascade still never lowers the version: its head's version is at least the
# base's. A fork's branch of that name is not exempt, and neither is a branch
# that only contains "cascade/" (feature/cascade/x).
#
# The head branch is GITHUB_HEAD_REF; HEAD_REPO is the head repository's full
# name (github.event.pull_request.head.repo.full_name). The versions: the
# head's from the file as checked out (the pull request's merge ref), the
# base's through the API at BASE_REF (the pull request's base branch), so the
# job needs no git credential.
#
# What the version readers take. Anything else reads as no version (exit 2):
#   .env        the first line that starts with EDAMAME_VERSION=, quotes,
#               spaces and a carriage return removed. A line written
#               `export EDAMAME_VERSION=...` is not read.
#   Cargo.toml  the first `version = "..."` line of the [package] table. The
#               table header is [package] alone on its line (whitespace inside
#               the brackets is ignored; a comment after it is not), and the
#               value is a basic (double-quoted) string. Not read: a version
#               inherited from the workspace (version.workspace = true), a
#               dotted key outside the table (package.version = "..."), an
#               inline table, a literal (single-quoted) or multi-line string.
#
# Environment: GITHUB_EVENT_NAME (pull_request), GITHUB_REPOSITORY,
# GITHUB_HEAD_REF, HEAD_REPO, BASE_REF, GH_TOKEN.
#
# Exit status: 0 bumped, or a cascade that keeps or raises the version; 1 not
# bumped, or a cascade that lowers it; 2 could not tell (another event, a
# variable not set, the version file not checked out, a failed API read, a
# version that is not <x.y.z>). "Could not tell" never passes.
#
# bash 3.2 compatible.

set -uo pipefail

die() {  # <status> <message>
    echo "check_version: $2" >&2
    exit "$1"
}

[[ $# -eq 1 ]] || die 2 "usage: ci/check_version.sh <.env|Cargo.toml>"
VERSION_FILE="$1"
VERSION_KIND="$(basename "$VERSION_FILE")"
case "$VERSION_KIND" in
    .env | Cargo.toml) ;;
    *) die 2 "unknown version file ${VERSION_FILE} (.env or Cargo.toml)" ;;
esac

# The version a file of that kind holds, read on stdin (the header says what
# is read). Nothing when it holds none.
read_version() {  # <.env|Cargo.toml>
    case "$1" in
        .env)
            sed -n 's/^EDAMAME_VERSION=//p' | head -1 | tr -d "\"' \r"
            ;;
        Cargo.toml)
            awk '/^[[:space:]]*\[/ { section = $0; gsub(/[[:space:]]/, "", section); next }
                 section == "[package]" && /^[[:space:]]*version[[:space:]]*=/ {
                     sub(/^[^=]*=[[:space:]]*/, ""); sub(/[[:space:]]*(#.*)?$/, ""); gsub(/"/, "")
                     print; exit }'
            ;;
    esac
}

valid_version() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }

# 0 when <a> is greater than <b>, both <x.y.z>.
version_greater() {  # <a> <b>
    local a1 a2 a3 b1 b2 b3
    IFS=. read -r a1 a2 a3 <<< "$1"
    IFS=. read -r b1 b2 b3 <<< "$2"
    # 10#: a leading zero is a decimal digit, not an octal number.
    if ((10#$a1 != 10#$b1)); then ((10#$a1 > 10#$b1)); return; fi
    if ((10#$a2 != 10#$b2)); then ((10#$a2 > 10#$b2)); return; fi
    ((10#$a3 > 10#$b3))
}

repo="${GITHUB_REPOSITORY:-}"
[[ -n "$repo" ]] || die 2 "GITHUB_REPOSITORY is not set"
[[ "${GITHUB_EVENT_NAME:-}" == "pull_request" ]] \
    || die 2 "runs on pull_request, not on '${GITHUB_EVENT_NAME:-}'"

# The head branch and its repository.
head_ref="${GITHUB_HEAD_REF:-}"
head_repo="${HEAD_REPO:-}"
[[ -n "$head_ref" ]] || die 2 "GITHUB_HEAD_REF is not set"
cascade=0
if [[ "$head_ref" == cascade/* && "$head_repo" == "$repo" ]]; then
    cascade=1
fi

# The versions.
[[ -f "$VERSION_FILE" ]] || die 2 "${VERSION_FILE} is not in the checkout"
head_version="$(read_version "$VERSION_KIND" < "$VERSION_FILE")"
valid_version "$head_version" || die 2 "the head's ${VERSION_FILE} holds no <x.y.z> version (read '${head_version}')"

# An empty ref would read the repository's default branch, not the base.
base_ref="${BASE_REF:-}"
[[ -n "$base_ref" ]] || die 2 "BASE_REF is not set"
if ! base_content="$(gh api -H 'Accept: application/vnd.github.raw+json' \
    "repos/${repo}/contents/${VERSION_FILE}?ref=${base_ref}")"; then
    die 2 "could not read ${VERSION_FILE} of ${repo} at ${base_ref}"
fi
base_version="$(read_version "$VERSION_KIND" <<< "$base_content")"
valid_version "$base_version" || die 2 "${VERSION_FILE} at ${base_ref} holds no <x.y.z> version (read '${base_version}')"

echo "Head (${head_ref}) version: ${head_version}"
echo "Base (${base_ref}) version: ${base_version}"
if [[ "$cascade" == "1" ]]; then
    if version_greater "$base_version" "$head_version"; then
        echo "check_version: cascade branch ${head_ref} lowers the version from ${base_version} to ${head_version}." >&2
        exit 1
    fi
    echo "Head branch ${head_ref} is a cascade branch of ${repo}: no version bump required, and the version is not lowered."
    exit 0
fi
if version_greater "$head_version" "$base_version"; then
    echo "The version is bumped."
    exit 0
fi
echo "check_version: ${head_version} is not greater than ${base_version}: bump the version (make all_version) before merging into main." >&2
exit 1
