#!/usr/bin/env bash
# Smoke-test gate library loader for plex-vaapi.
#
# Sourced by scripts/test-vaapi.sh. Defines the gate-result globals consumed
# by the driver, declares the shared readonly constants and helper functions,
# and sources the four per-category gate files. Gate categories are split so
# each file stays comfortably under [Rule: 500 Lines Maximum].

readonly PMS_DIR="/usr/lib/plexmediaserver"
readonly INIT_COMPLETE_PATTERN="\\[vaapi-amdgpu\\] init complete"
readonly TRANSCODE_FIXTURE_IN_CONTAINER="/tmp/test-vaapi-fixture.mov"

# Globals set by each gate (consumed by the driver after the gate returns).
# GATE_TYPE classifies the gate for the driver's exit-code logic — required
# failures block the exit code, advisory failures do not, prereq failures
# short-circuit the rest of the run. See docs/test-harness-schema.md.
# shellcheck disable=SC2034  # read by the driver in scripts/test-vaapi.sh
GATE_NAME=""
# shellcheck disable=SC2034  # read by the driver in scripts/test-vaapi.sh
GATE_STATUS=""
# shellcheck disable=SC2034  # read by the driver in scripts/test-vaapi.sh
GATE_DETAIL=""
# shellcheck disable=SC2034  # read by the driver in scripts/test-vaapi.sh
GATE_TYPE=""

# Timestamp captured by gate_container_running before the container is touched.
# gate_init_log_clean uses it to scope its log read with docker logs --since,
# avoiding the previous-lifecycle race documented in
# [Rule: Cross-Restart Log Inspection Uses Pre-Restart Timestamp].
# shellcheck disable=SC2034  # read by gate_init_log_clean
INIT_START_TS=""

# Helper — redact known secret shapes from arbitrary text. Used for the
# stderr capture surface in the transcode gate when ffmpeg fails. The argv
# surface uses _extract_safe_argv (deny-by-default) instead.
# [Rule: No Secrets in Repo]
_redact() {
    sed -E \
        -e 's/X-Plex-Token=[A-Za-z0-9_-]+/X-Plex-Token=REDACTED/g' \
        -e 's/[?&]token=[A-Za-z0-9_-]+/\&token=REDACTED/g' \
        -e 's/Plex-Token=[A-Za-z0-9_-]+/Plex-Token=REDACTED/g' \
        -e 's/--token=[A-Za-z0-9_-]+/--token=REDACTED/g' \
        -e 's/-token[ =][A-Za-z0-9_-]+/-token=REDACTED/g' \
        -e 's/claim=[A-Za-z0-9_-]+/claim=REDACTED/g' \
        -e 's/(token|claim|key|secret)[a-zA-Z_-]*=[A-Za-z0-9_-]{20,}/\1=REDACTED/gi'
}

# Helper — return 0 if /dev/dri/renderD128 is exposed to this host, else 1.
_host_has_dri() {
    [ -e /dev/dri/renderD128 ]
}

# Helper — fetch the tail of the container log without colour escapes.
_container_log_tail() {
    local container="$1"
    local lines="${2:-200}"
    docker logs "$container" 2>&1 | tail -n "$lines"
}

# Helper pair — save and restore the GATE_* globals around a sub-gate call.
# Used by gate_idempotency_restart's post-restart revalidation so a sub-gate's
# success or failure does not pollute the caller's reported gate state. The
# names are global-scoped because Bash 4 does not have multi-value local
# returns and we want a single calling convention across all sub-gate paths.
# shellcheck disable=SC2034  # _SAVED_* are read by _restore_gate_state
_save_gate_state() {
    _SAVED_NAME="$GATE_NAME"
    _SAVED_STATUS="$GATE_STATUS"
    _SAVED_DETAIL="$GATE_DETAIL"
    _SAVED_TYPE="$GATE_TYPE"
}

_restore_gate_state() {
    GATE_NAME="$_SAVED_NAME"
    GATE_STATUS="$_SAVED_STATUS"
    GATE_DETAIL="$_SAVED_DETAIL"
    GATE_TYPE="$_SAVED_TYPE"
}

# Source the per-category gate files. The path is computed from this file's
# location so the driver can source gates.sh from any working directory.
_GATES_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=gates-prereq.sh
. "$_GATES_LIB_DIR/gates-prereq.sh"
# shellcheck source=gates-wrapper.sh
. "$_GATES_LIB_DIR/gates-wrapper.sh"
# shellcheck source=gates-transcode.sh
. "$_GATES_LIB_DIR/gates-transcode.sh"
# shellcheck source=gates-idempotency.sh
. "$_GATES_LIB_DIR/gates-idempotency.sh"
