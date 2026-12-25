#!/usr/bin/env bash
#
# Offline tests of ci/check_version.sh (byte-identical in edamame_app and
# edamame_helper, as is the script). gh is a stub that answers from files (a
# version file at a ref; an empty ref reads the default branch, main, as the
# API does) and records its calls. The script runs under the bash that runs
# this file.
#
#   bash ci/test_check_version.sh
#   /bin/bash ci/test_check_version.sh    # bash 3.2 on macOS
#
# bash 3.2 compatible.

set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
SCRIPT="$HERE/check_version.sh"
REPO=edamametechnologies/edamame_example

WORK="$(mktemp -d "${TMPDIR:-/tmp}/check_version_test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/bin"
cat > "$WORK/bin/gh" << 'EOF'
#!/usr/bin/env bash
# Stub gh: `gh api [-H <header>] repos/<owner>/<repo>/contents/<file>?ref=<ref>`,
# answered from $STUB_DIR/contents/<ref>/<file>.
echo "gh $*" >> "$STUB_DIR/calls.log"
path=""
while [ $# -gt 0 ]; do
    case "$1" in
        api) ;;
        -H) shift ;;
        *) path="$1" ;;
    esac
    shift
done
case "$path" in
    repos/*/*/contents/*)
        [ -f "$STUB_DIR/fail_contents" ] && { echo "gh: HTTP 403" >&2; exit 1; }
        ref=""
        case "$path" in *\?ref=*) ref="${path#*\?ref=}" ;; esac
        # The API reads the default branch when the ref is empty or absent.
        [ -n "$ref" ] || ref=main
        file="${path%%\?*}"
        file="${file#repos/*/*/contents/}"
        f="$STUB_DIR/contents/${ref}/${file}"
        [ -f "$f" ] || { echo "gh: HTTP 404" >&2; exit 1; }
        cat "$f"
        ;;
    *)
        echo "stub gh: unexpected call $path" >&2
        exit 1
        ;;
esac
EOF
chmod +x "$WORK/bin/gh"

PASS=0
FAILED=()

# A fresh case: the checkout (cwd), the stub's answers, the environment.
setup() {
    T="$(mktemp -d "$WORK/case.XXXXXX")"
    export STUB_DIR="$T/stub"
    mkdir -p "$STUB_DIR/contents" "$T/checkout"
    : > "$STUB_DIR/calls.log"
    unset GITHUB_EVENT_NAME GITHUB_HEAD_REF HEAD_REPO BASE_REF GITHUB_REF
    export GITHUB_REPOSITORY="$REPO"
}

# env_version <file> <version> [<ref>]: the checkout's (no ref) or the base's
# version file at <ref>.
env_version() {
    local dir="$T/checkout"
    [ $# -ge 3 ] && dir="$STUB_DIR/contents/$3"
    mkdir -p "$dir"
    case "$1" in
        .env) printf 'EDAMAME_VERSION=%s\nEDAMAME_BUILD=1\n' "$2" > "$dir/.env" ;;
        Cargo.toml)
            printf '[workspace.package]\nversion = "9.9.9"\n\n[package]\nname = "x"\nversion = "%s" # the release\n\n[dependencies]\nfoo = { version = "7.7.7" }\n' \
                "$2" > "$dir/Cargo.toml"
            ;;
    esac
}

on_pull_request() {  # <head ref> [<head repo>]
    export GITHUB_EVENT_NAME=pull_request GITHUB_HEAD_REF="$1" HEAD_REPO="${2:-$REPO}" BASE_REF=main
}

run() {  # <version file>
    (cd "$T/checkout" && PATH="$WORK/bin:$PATH" "$BASH" "$SCRIPT" "$1") > "$T/out" 2>&1
    RC=$?
}

check() {  # <description> <command...>
    local what="$1"
    shift
    "$@" && return 0
    echo "    FAILED: $what"
    return 1
}
said() { grep -qF -- "$1" "$T/out"; }
called() { grep -qF -- "$1" "$STUB_DIR/calls.log"; }
rc_is() { [ "$RC" -eq "$1" ]; }
no_api_call() { [ ! -s "$STUB_DIR/calls.log" ]; }

# --------------------------------------------------------------------------- #

test_cascade_pr_without_bump_passes() {
    setup
    env_version .env 2.3.6
    env_version .env 2.3.6 main
    on_pull_request cascade/20261220-120000
    run .env
    local ok=0
    check "exit 0 (got $RC)" rc_is 0 || ok=1
    check "says why" said "is a cascade branch of $REPO: no version bump required" || ok=1
    check "reads the base at main" called "contents/.env?ref=main" || ok=1
    return "$ok"
}

# A cascade needs no bump, but never lowers the version (a branch cut from an
# older main, a stale lock of the version file).
test_cascade_pr_never_lowers_the_version() {
    local ok=0 head base want
    for spec in "2.3.5 2.3.6 1" "2.2.9 2.3.6 1" "1.9.9 2.0.0 1" "2.3.6 2.3.6 0" "2.3.7 2.3.6 0" "2.4.0 2.3.9 0"; do
        # shellcheck disable=SC2086 # three words
        set -- $spec
        head="$1" base="$2" want="$3"
        setup
        env_version .env "$head"
        env_version .env "$base" main
        on_pull_request cascade/20261220-120000
        run .env
        check "cascade $head against $base: exit $want (got $RC)" rc_is "$want" || ok=1
        if [ "$want" = "1" ]; then
            check "cascade $head against $base: says it lowers" said "lowers the version from $base to $head" || ok=1
        fi
    done
    return "$ok"
}

test_feature_pr_without_bump_fails() {
    setup
    env_version .env 2.3.6
    env_version .env 2.3.6 main
    on_pull_request feature/x
    run .env
    local ok=0
    check "exit 1 (got $RC)" rc_is 1 || ok=1
    check "names both versions" said "2.3.6 is not greater than 2.3.6" || ok=1
    check "reads the base at main" called "contents/.env?ref=main" || ok=1
    return "$ok"
}

test_patch_bump_passes() {
    setup
    env_version .env 2.3.7
    env_version .env 2.3.6 main
    on_pull_request feature/x
    run .env
    check "exit 0 (got $RC)" rc_is 0
}

# The workflow this replaces never compared minors (`if ["$MAIN_MINOR" ...`):
# a branch at 2.2.9 passed against main at 2.3.6.
test_lower_minor_fails() {
    setup
    env_version .env 2.2.9
    env_version .env 2.3.6 main
    on_pull_request feature/x
    run .env
    check "exit 1 (got $RC)" rc_is 1
}

test_minor_and_major_bumps() {
    local ok=0 head base want
    for spec in "2.4.0 2.3.9 0" "3.0.0 2.9.9 0" "1.9.9 2.0.0 1" "2.3.5 2.3.6 1" "2.3.08 2.3.7 0" "2.10.0 2.9.0 0"; do
        # shellcheck disable=SC2086 # three words
        set -- $spec
        head="$1" base="$2" want="$3"
        setup
        env_version .env "$head"
        env_version .env "$base" main
        on_pull_request feature/x
        run .env
        check "$head against $base: exit $want (got $RC)" rc_is "$want" || ok=1
    done
    return "$ok"
}

test_fork_cascade_branch_is_checked() {
    setup
    env_version .env 2.3.6
    env_version .env 2.3.6 main
    on_pull_request cascade/20261220-120000 someone/edamame_example
    run .env
    check "exit 1 (got $RC)" rc_is 1
}

test_deleted_fork_cascade_branch_is_checked() {
    setup
    env_version .env 2.3.6
    env_version .env 2.3.6 main
    on_pull_request cascade/20261220-120000
    export HEAD_REPO=""
    run .env
    check "exit 1 (got $RC)" rc_is 1
}

test_branch_containing_cascade_is_checked() {
    setup
    env_version .env 2.3.6
    env_version .env 2.3.6 main
    on_pull_request feature/cascade/x
    run .env
    check "exit 1 (got $RC)" rc_is 1
}

test_base_read_failure_fails() {
    local ok=0 branch
    for branch in feature/x cascade/20261220-120000; do
        setup
        env_version .env 2.3.7
        touch "$STUB_DIR/fail_contents"
        on_pull_request "$branch"
        run .env
        check "$branch: exit 2 (got $RC)" rc_is 2 || ok=1
        check "$branch: says so" said "could not read .env" || ok=1
    done
    return "$ok"
}

# The check is advisory and runs on pull requests only: a merge group or a
# push could not be told apart from a pull request it does not describe.
test_other_event_fails() {
    local ok=0 event
    for event in push merge_group workflow_dispatch ""; do
        setup
        env_version .env 2.3.7
        env_version .env 2.3.6 main
        export GITHUB_EVENT_NAME="$event" GITHUB_REF=refs/heads/main GITHUB_HEAD_REF=feature/x HEAD_REPO="$REPO" BASE_REF=main
        run .env
        check "'$event': exit 2 (got $RC)" rc_is 2 || ok=1
        check "'$event': no API call" no_api_call || ok=1
    done
    return "$ok"
}

test_repository_unset_fails() {
    setup
    env_version .env 2.3.7
    env_version .env 2.3.6 main
    on_pull_request cascade/20261220-120000 ""
    unset GITHUB_REPOSITORY
    run .env
    local ok=0
    check "exit 2 (got $RC)" rc_is 2 || ok=1
    check "says so" said "GITHUB_REPOSITORY is not set" || ok=1
    check "no API call" no_api_call || ok=1
    return "$ok"
}

test_head_branch_unset_fails() {
    setup
    env_version .env 2.3.7
    env_version .env 2.3.6 main
    on_pull_request feature/x
    unset GITHUB_HEAD_REF
    run .env
    local ok=0
    check "exit 2 (got $RC)" rc_is 2 || ok=1
    check "says so" said "GITHUB_HEAD_REF is not set" || ok=1
    return "$ok"
}

test_missing_head_version_file_fails() {
    local ok=0 branch
    for branch in feature/x cascade/20261220-120000; do
        setup
        env_version .env 2.3.6 main
        on_pull_request "$branch"
        run .env
        check "$branch: exit 2 (got $RC)" rc_is 2 || ok=1
        check "$branch: says so" said ".env is not in the checkout" || ok=1
        check "$branch: no API call" no_api_call || ok=1
    done
    return "$ok"
}

# An empty ref reads the default branch: the comparison would then use a
# base the pull request does not have.
test_empty_base_ref_fails() {
    local ok=0 branch
    for branch in feature/x cascade/20261220-120000; do
        setup
        env_version .env 2.3.7
        env_version .env 2.3.6 main
        on_pull_request "$branch"
        export BASE_REF=""
        run .env
        check "$branch: exit 2 (got $RC)" rc_is 2 || ok=1
        check "$branch: says so" said "BASE_REF is not set" || ok=1
        check "$branch: no API call" no_api_call || ok=1
    done
    return "$ok"
}

test_unparsable_head_version_fails() {
    local ok=0 v
    for v in 2.3 v2.3.6 "" 2.3.6-beta; do
        setup
        env_version .env "$v"
        env_version .env 2.3.6 main
        on_pull_request feature/x
        run .env
        check "head '$v': exit 2 (got $RC)" rc_is 2 || ok=1
    done
    return "$ok"
}

test_unparsable_base_version_fails() {
    local ok=0 v branch
    for branch in feature/x cascade/20261220-120000; do
        for v in 2.3 v2.3.6 "" 2.3.6-beta; do
            setup
            env_version .env 2.3.7
            env_version .env "$v" main
            on_pull_request "$branch"
            run .env
            check "$branch, base '$v': exit 2 (got $RC)" rc_is 2 || ok=1
            check "$branch, base '$v': says so" said ".env at main holds no <x.y.z> version" || ok=1
        done
    done
    return "$ok"
}

test_cargo_toml_reads_the_package_version() {
    local ok=0
    setup
    env_version Cargo.toml 2.3.6
    env_version Cargo.toml 2.3.5 main
    on_pull_request feature/x
    run Cargo.toml
    check "bump: exit 0 (got $RC)" rc_is 0 || ok=1
    check "head is [package]'s version" said "Head (feature/x) version: 2.3.6" || ok=1
    check "base is [package]'s version" said "Base (main) version: 2.3.5" || ok=1
    setup
    env_version Cargo.toml 2.3.6
    env_version Cargo.toml 2.3.6 main
    on_pull_request feature/x
    run Cargo.toml
    check "no bump: exit 1 (got $RC)" rc_is 1 || ok=1
    return "$ok"
}

# The shapes the header says are not read: each reads as no version.
test_cargo_toml_shapes_not_read() {
    local ok=0 shape
    for shape in 'workspace' 'header_comment' 'dotted' 'literal'; do
        setup
        case "$shape" in
            workspace) printf '[package]\nname = "x"\nversion.workspace = true\n' ;;
            header_comment) printf '[package] # the crate\nname = "x"\nversion = "2.3.7"\n' ;;
            dotted) printf 'package.name = "x"\npackage.version = "2.3.7"\n' ;;
            literal) printf "[package]\nname = \"x\"\nversion = '2.3.7'\n" ;;
        esac > "$T/checkout/Cargo.toml"
        env_version Cargo.toml 2.3.6 main
        on_pull_request feature/x
        run Cargo.toml
        check "$shape: exit 2 (got $RC)" rc_is 2 || ok=1
    done
    return "$ok"
}

# The repository's own version file parses (the file this copy checks).
test_this_repository_version_file_parses() {
    local file
    if grep -q '^EDAMAME_VERSION=' "$REPO_ROOT/.env" 2> /dev/null; then
        file=.env
    elif [ -f "$REPO_ROOT/Cargo.toml" ]; then
        file=Cargo.toml
    else
        echo "    FAILED: neither .env with EDAMAME_VERSION nor Cargo.toml in $REPO_ROOT"
        return 1
    fi
    setup
    cp "$REPO_ROOT/$file" "$T/checkout/$file"
    mkdir -p "$STUB_DIR/contents/main"
    printf '%s\n' '[package]' 'version = "0.0.0"' > "$STUB_DIR/contents/main/Cargo.toml"
    printf '%s\n' 'EDAMAME_VERSION=0.0.0' > "$STUB_DIR/contents/main/.env"
    on_pull_request feature/x
    run "$file"
    check "$file: exit 0 against 0.0.0 (got $RC; $(tail -1 "$T/out"))" rc_is 0
}

test_usage() {
    local ok=0
    setup
    on_pull_request feature/x
    run README.md
    check "unknown file: exit 2 (got $RC)" rc_is 2 || ok=1
    (cd "$T/checkout" && PATH="$WORK/bin:$PATH" "$BASH" "$SCRIPT") > "$T/out" 2>&1
    RC=$?
    check "no argument: exit 2 (got $RC)" rc_is 2 || ok=1
    return "$ok"
}

# --------------------------------------------------------------------------- #

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do
    printf '%-52s ' "${t#test_}"
    if ("$t"); then
        echo "ok"
        PASS=$((PASS + 1))
    else
        echo "FAIL"
        FAILED+=("${t#test_}")
    fi
done
echo ""
echo "${PASS} passed, ${#FAILED[@]} failed${FAILED[*]:+: ${FAILED[*]}}"
[ ${#FAILED[@]} -eq 0 ]
