#!/usr/bin/env bash
# Identity and idempotency gates: identity-stable, idempotency-restart.
# Sourced by gates.sh; do not invoke directly.

# Helper — read /identity from inside the container and return a 12-char
# sha256 prefix of the MachineIdentifier. The raw identifier never lives in
# a shell variable beyond this function's stdin/stdout pipeline, so a future
# GATE_DETAIL line cannot accidentally surface it. The hash is stable across
# reads of the same container, so equality-by-hash proves stability without
# letting the value escape.
_read_identity() {
    local container="$1"
    docker exec "$container" sh -c "curl -sk https://localhost:32400/identity 2>/dev/null" \
        | grep -oE 'machineIdentifier="[^"]+"' \
        | head -1 \
        | sed 's/machineIdentifier="//; s/"$//' \
        | sha256sum \
        | cut -c1-12 \
        || true
}

# ---------------------------------------------------------------------------
# Gate 8 — identity-stable (advisory)
# Two reads of /identity from inside the container; hashed MachineIdentifier
# matches. The identifier value itself is NEVER held in a shell variable.
# Advisory because a transient identity flap (Plex re-claim, library
# discovery) is recoverable and should not block a release.
# ---------------------------------------------------------------------------
gate_identity_stable() {
    GATE_NAME="identity-stable"
    GATE_TYPE="advisory"
    local container="$1"
    local first second
    first=$(_read_identity "$container")
    if [ -z "$first" ]; then
        GATE_STATUS="fail"
        GATE_DETAIL="could not read MachineIdentifier from /identity"
        return 0
    fi
    sleep 1
    second=$(_read_identity "$container")
    if [ -z "$second" ]; then
        GATE_STATUS="fail"
        GATE_DETAIL="second /identity read returned empty"
        return 0
    fi
    if [ "$first" = "$second" ]; then
        GATE_STATUS="pass"
        GATE_DETAIL="MachineIdentifier hash stable across two reads"
    else
        GATE_STATUS="fail"
        GATE_DETAIL="MachineIdentifier hash drift detected between reads"
    fi
}

# Post-restart revalidation — runs the load-bearing sub-gates against the
# restarted container, isolating each call inside _save_gate_state /
# _restore_gate_state so a sub-gate's status cannot pollute the caller's
# reported state. Returns 0 if every sub-gate passes; non-zero on first
# failure, with $_POST_RESTART_FAIL_NAME and $_POST_RESTART_FAIL_DETAIL
# carrying the failing sub-gate's data for the caller's diagnostic line.
_run_post_restart_revalidation() {
    local container="$1"
    local sub
    _POST_RESTART_FAIL_NAME=""
    _POST_RESTART_FAIL_DETAIL=""
    # Order matters: wrapper-present is the cheapest check; transcoder-hwaccels
    # and vainfo-profiles probe the bundle; transcode-argv-vaapi exercises the
    # full pipeline and is slowest. Fail early on the cheap checks.
    for sub in gate_wrapper_present gate_transcoder_hwaccels gate_vainfo_profiles gate_transcode_argv_vaapi; do
        _save_gate_state
        "$sub" "$container"
        # Treat only "fail" as blocking revalidation. A "skipped" sub-gate
        # (e.g. vainfo on a hosted runner without /dev/dri) is a legitimate
        # prereq-absent skip and not a regression; revalidation must still
        # pass on those hosts so idempotency-restart works in the hosted
        # smoke job too.
        if [ "$GATE_STATUS" = "fail" ]; then
            _POST_RESTART_FAIL_NAME="$GATE_NAME"
            _POST_RESTART_FAIL_DETAIL="$GATE_DETAIL"
            _restore_gate_state
            return 1
        fi
        _restore_gate_state
    done
    return 0
}

# ---------------------------------------------------------------------------
# Gate 9 — idempotency-restart (required)
# [Rule: Idempotency of Init Script]
# Opt-in via INCLUDE_RESTART=1 because docker restart is a state change.
# Captures pre-restart wrapper sha; restarts; waits for init complete;
# asserts "already wrapped" log line for both binaries (scoped to the
# pre-restart timestamp per [Rule: Cross-Restart Log Inspection]); sha
# unchanged; full mandatory subset re-passes via _run_post_restart_revalidation.
# ---------------------------------------------------------------------------
gate_idempotency_restart() {
    GATE_NAME="idempotency-restart"
    GATE_TYPE="required"
    local container="$1"
    if [ "${INCLUDE_RESTART:-0}" != "1" ]; then
        GATE_STATUS="skipped"
        GATE_DETAIL="requires --include-restart (gate restarts the container)"
        return 0
    fi
    local pre_sha post_sha
    pre_sha=$(docker exec "$container" sha256sum "${PMS_DIR}/Plex Transcoder" 2>/dev/null \
        | awk '{print $1}')
    local restart_ts
    restart_ts=$(date -u +%s)
    if ! docker restart "$container" >/dev/null 2>&1; then
        GATE_STATUS="fail"
        GATE_DETAIL="docker restart $container failed"
        return 0
    fi
    local deadline=$((SECONDS + 30))
    local saw_complete=0
    while [ "$SECONDS" -lt "$deadline" ]; do
        if docker logs --since "$restart_ts" "$container" 2>&1 \
            | grep -qE "$INIT_COMPLETE_PATTERN"; then
            saw_complete=1
            break
        fi
        sleep 1
    done
    if [ "$saw_complete" -eq 0 ]; then
        GATE_STATUS="fail"
        GATE_DETAIL="init complete not reached within 30s after restart"
        return 0
    fi
    local restart_log
    restart_log=$(docker logs --since "$restart_ts" "$container" 2>&1)
    if ! grep -qF "Transcoder already wrapped" <<<"$restart_log"; then
        GATE_STATUS="fail"
        GATE_DETAIL="restart log missing 'Transcoder already wrapped' (idempotency branch not taken for Plex Transcoder)"
        return 0
    fi
    if ! grep -qF "Media Server already wrapped" <<<"$restart_log"; then
        GATE_STATUS="fail"
        GATE_DETAIL="restart log missing 'Media Server already wrapped' (idempotency branch not taken for Plex Media Server)"
        return 0
    fi
    post_sha=$(docker exec "$container" sha256sum "${PMS_DIR}/Plex Transcoder" 2>/dev/null \
        | awk '{print $1}')
    if [ -z "$pre_sha" ] || [ -z "$post_sha" ]; then
        GATE_STATUS="fail"
        GATE_DETAIL="could not sha256sum wrapper (file missing pre or post restart)"
        return 0
    fi
    if [ "$pre_sha" != "$post_sha" ]; then
        GATE_STATUS="fail"
        GATE_DETAIL="Plex Transcoder wrapper sha changed across restart"
        return 0
    fi
    if ! _run_post_restart_revalidation "$container"; then
        GATE_STATUS="fail"
        GATE_DETAIL="post-restart revalidation failed at $_POST_RESTART_FAIL_NAME: $_POST_RESTART_FAIL_DETAIL"
        return 0
    fi
    GATE_STATUS="pass"
    GATE_DETAIL="restart took idempotent branch; sha stable; wrapper+hwaccels+vainfo+transcode-argv re-pass"
}
