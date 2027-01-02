#!/usr/bin/env bash
# Offline tests of stable_channels_gate.sh (a fake gh), the gate of the
# release workflow's Chocolatey steps. The same section is in
# edamame_posture and edamame_cli tests/release/channel_scripts_test.sh.
#
#   bash tests/release/channel_gate_test.sh
#
set -u

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPTS="$REPO_ROOT/.github/scripts"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok   - %s\n' "$1"; }
not_ok() { FAIL=$((FAIL + 1)); printf 'FAIL - %s\n' "$1"; }
sha() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi
}
run() {
    RC=0
    "$@" > "$WORK/out" 2> "$WORK/err" || RC=$?
}
expect() {
    local label="$1" want_rc="$2" pattern="$3"
    if [ "$RC" -eq "$want_rc" ] && grep -q -- "$pattern" "$WORK/out" "$WORK/err"; then
        ok "$label"
    else
        not_ok "$label (status $RC, wanted $want_rc and '$pattern'): $(cat "$WORK/out" "$WORK/err")"
    fi
}

# --- stable_channels_gate.sh -------------------------------------------------
mkdir -p "$WORK/bin"
cat > "$WORK/bin/gh" <<'S'
#!/usr/bin/env bash
[ -n "${FAKE_STATE:-}" ] || exit 1
echo "$FAKE_STATE"
S
chmod +x "$WORK/bin/gh"
gate() { run env PATH="$WORK/bin:$PATH" FAKE_STATE="$1" bash "$SCRIPTS/stable_channels_gate.sh" o/r v1.2.3 "$2"; }
gate published true
expect "gate: a prerelease assembly moves no stable channel" 0 "stable=false"
gate published false
expect "gate: a published release built without prerelease assembly moves them" 0 "stable=true"
gate prerelease false
expect "gate: a release still a prerelease moves none" 0 "stable=false"
gate draft false
expect "gate: a draft moves none" 0 "stable=false"
gate "" false
expect "gate: an unreadable release fails the run" 1 "Cannot read release"
gate $'published\r' false
expect "gate: a carriage return after the state changes nothing" 0 "stable=true"
gate something false
expect "gate: a state it does not know fails the run" 1 "unknown state"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
