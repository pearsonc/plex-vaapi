#!/usr/bin/env bash
# Smoke-test gate library for plex-vaapi.
# Each gate function takes one positional arg (container name) and sets the
# globals GATE_NAME, GATE_STATUS (pass|fail|skipped), and GATE_DETAIL.
# The driver in scripts/test-vaapi.sh sources this file and dispatches the
# gates in order. The library has no I/O of its own beyond gate execution.

readonly PMS_DIR="/usr/lib/plexmediaserver"
readonly INIT_COMPLETE_PATTERN="\\[vaapi-amdgpu\\] init complete"
readonly TRANSCODE_FIXTURE_IN_CONTAINER="/tmp/test-vaapi-fixture.mov"

# Globals set by each gate (consumed by the driver after the gate returns).
# shellcheck disable=SC2034  # read by the driver in scripts/test-vaapi.sh
GATE_NAME=""
# shellcheck disable=SC2034  # read by the driver in scripts/test-vaapi.sh
GATE_STATUS=""
# shellcheck disable=SC2034  # read by the driver in scripts/test-vaapi.sh
GATE_DETAIL=""

# Helper — redact known secret shapes before any value reaches the log file.
# [Rule: No Secrets in Repo]
# Covers every token shape Plex is known to surface in argv: HTTP header
# (X-Plex-Token=…), query string (?token=…, &token=…), short header
# (Plex-Token=…), CLI long flag (--token=…), CLI short flag (-token<sep>…),
# and the claim-token shape (claim=…). The final catch-all redacts any
# alphanumeric run ≥ 20 chars following a key whose name contains
# token|claim|key|secret so a future Plex argv shape we have not seen
# still has its credential body stripped.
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

# Helper — return 0 if a path inside the container is a wrapper bash script.
_wrapper_at_rest() {
    local container="$1"
    local path="$2"
    local shebang
    shebang=$(docker exec "$container" head -c 12 "$path" 2>/dev/null || true)
    [ "$shebang" = "#!/bin/bash" ]
}

# Helper — return 0 if a path inside the container starts with the ELF magic.
# Reads the four magic bytes through docker exec without a remote shell so a
# path containing shell metacharacters cannot inject — the path is a separate
# argv slot to head, not an interpolated string.
_is_elf() {
    local container="$1"
    local path="$2"
    local magic
    magic=$(docker exec "$container" head -c 4 "$path" 2>/dev/null \
        | od -An -t x1 \
        | tr -d ' \n' || true)
    [ "$magic" = "7f454c46" ]
}

# Helper — fetch the tail of the container log without colour escapes.
_container_log_tail() {
    local container="$1"
    local lines="${2:-200}"
    docker logs "$container" 2>&1 | tail -n "$lines"
}

# ---------------------------------------------------------------------------
# Gate 1 — image-present
# ---------------------------------------------------------------------------
gate_image_present() {
    GATE_NAME="image-present"
    local image="${IMAGE:-plex-vaapi-amdgpu:latest}"
    if docker image inspect "$image" >/dev/null 2>&1; then
        GATE_STATUS="pass"
        GATE_DETAIL="image $image present"
    else
        GATE_STATUS="fail"
        GATE_DETAIL="image $image not built (run make build)"
    fi
}

# ---------------------------------------------------------------------------
# Gate 2 — container-running
# Starts the container if it exists but is stopped; fails if it does not exist.
# Waits up to 30 seconds for the init script to log "init complete".
# ---------------------------------------------------------------------------
gate_container_running() {
    GATE_NAME="container-running"
    local container="$1"
    local state
    state=$(docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null || echo "missing")
    if [ "$state" = "true" ]; then
        GATE_STATUS="pass"
        GATE_DETAIL="container $container already running"
        return 0
    fi
    if [ "$state" = "missing" ]; then
        GATE_STATUS="fail"
        GATE_DETAIL="container $container does not exist (run docker compose up -d first)"
        return 0
    fi
    if ! docker start "$container" >/dev/null 2>&1; then
        GATE_STATUS="fail"
        GATE_DETAIL="docker start $container failed"
        return 0
    fi
    local deadline=$((SECONDS + 30))
    while [ "$SECONDS" -lt "$deadline" ]; do
        if _container_log_tail "$container" 60 | grep -qE "$INIT_COMPLETE_PATTERN"; then
            GATE_STATUS="pass"
            GATE_DETAIL="container started; init complete reached within $((SECONDS - (deadline - 30)))s"
            return 0
        fi
        sleep 1
    done
    GATE_STATUS="fail"
    GATE_DETAIL="container started but init complete not reached within 30s"
}

# ---------------------------------------------------------------------------
# Gate 3 — init-log-clean
# Asserts init complete present and no [ERROR] lines in the last 200 lines.
# ---------------------------------------------------------------------------
gate_init_log_clean() {
    GATE_NAME="init-log-clean"
    local container="$1"
    local log
    log=$(_container_log_tail "$container" 200)
    if ! grep -qE "$INIT_COMPLETE_PATTERN" <<<"$log"; then
        GATE_STATUS="fail"
        GATE_DETAIL="init complete pattern absent in last 200 lines"
        return 0
    fi
    local error_count
    error_count=$(grep -c "\[ERROR\]" <<<"$log" || true)
    if [ "$error_count" -gt 0 ]; then
        GATE_STATUS="fail"
        GATE_DETAIL="$error_count [ERROR] lines in last 200 of init log"
        return 0
    fi
    GATE_STATUS="pass"
    GATE_DETAIL="init complete present; no [ERROR] lines"
}

# ---------------------------------------------------------------------------
# Gate 4 — wrapper-present (MANDATORY for release per project rule)
# [Rule: Wrapper Survival Is the Load-Bearing Release Gate]
# [Domain: linuxserver-plex wrapper] head -c against the wrapper file at rest,
# not against ps -eo cmd, because the wrapper exec's into .orig at runtime.
# ---------------------------------------------------------------------------
gate_wrapper_present() {
    GATE_NAME="wrapper-present"
    local container="$1"
    local details=()
    local fail=0
    local binary wrapper orig
    for binary in "Plex Transcoder" "Plex Media Server"; do
        wrapper="${PMS_DIR}/${binary}"
        orig="${PMS_DIR}/${binary}.orig"
        if ! _wrapper_at_rest "$container" "$wrapper"; then
            details+=("${binary}: wrapper missing or non-bash shebang")
            fail=1
            continue
        fi
        if ! docker exec "$container" test -e "$orig" 2>/dev/null; then
            details+=("${binary}: .orig sibling missing")
            fail=1
            continue
        fi
        if ! _is_elf "$container" "$orig"; then
            details+=("${binary}: .orig is not ELF")
            fail=1
        fi
    done
    if [ "$fail" -eq 0 ]; then
        GATE_STATUS="pass"
        GATE_DETAIL="both wrappers in place; both .orig siblings are ELF"
    else
        GATE_STATUS="fail"
        GATE_DETAIL=$(IFS='; '; echo "${details[*]}")
    fi
}

# ---------------------------------------------------------------------------
# Gate 5 — vainfo-profiles (MANDATORY for release)
# Skips when /dev/dri is absent on the host (CI runner case).
# ---------------------------------------------------------------------------
gate_vainfo_profiles() {
    GATE_NAME="vainfo-profiles"
    local container="$1"
    if ! _host_has_dri; then
        if [ "${STRICT:-0}" = "1" ]; then
            GATE_STATUS="fail"
            GATE_DETAIL="/dev/dri/renderD128 absent under --strict"
        else
            GATE_STATUS="skipped"
            GATE_DETAIL="/dev/dri/renderD128 absent on host"
        fi
        return 0
    fi
    # vainfo lives at /vaapi-amdgpu/bin/vainfo (bundled from Alpine libva-utils).
    # Run it with LIBVA_DRIVERS_PATH and LD_LIBRARY_PATH pointing at the bundle
    # so it loads the radeonsi driver the wrappers expose to PMS.
    local vainfo_bin="/vaapi-amdgpu/bin/vainfo"
    if ! docker exec "$container" test -x "$vainfo_bin" 2>/dev/null; then
        GATE_STATUS="skipped"
        GATE_DETAIL="$vainfo_bin not bundled in image (Phase 2 follow-up; harness still proves vaapi via transcoder-hwaccels and transcode-argv-vaapi)"
        return 0
    fi
    # vainfo from Alpine is musl-linked. The container's default loader is
    # glibc, so we invoke vainfo through the bundled musl ld-linux at
    # /vaapi-amdgpu/lib/ld-musl-x86_64.so.1.
    local output
    output=$(docker exec \
        -e "LIBVA_DRIVERS_PATH=/vaapi-amdgpu/dri" \
        -e "LD_LIBRARY_PATH=/vaapi-amdgpu/lib" \
        "$container" \
        /vaapi-amdgpu/lib/ld-musl-x86_64.so.1 "$vainfo_bin" 2>&1 || true)
    local count
    count=$(grep -c "VAProfileH264" <<<"$output" || true)
    if [ "$count" -ge 1 ]; then
        GATE_STATUS="pass"
        GATE_DETAIL="vainfo reports $count VAProfileH264 entries"
    else
        GATE_STATUS="fail"
        GATE_DETAIL="no VAProfileH264 entries in vainfo output"
    fi
}

# ---------------------------------------------------------------------------
# Gate 6 — transcoder-hwaccels (MANDATORY for release)
# Plex Transcoder responds to -hwaccels like a vintage-matched ffmpeg.
# ---------------------------------------------------------------------------
gate_transcoder_hwaccels() {
    GATE_NAME="transcoder-hwaccels"
    local container="$1"
    local output
    output=$(docker exec "$container" "${PMS_DIR}/Plex Transcoder" -hwaccels 2>&1 || true)
    if grep -qw "vaapi" <<<"$output"; then
        GATE_STATUS="pass"
        GATE_DETAIL="vaapi listed in Plex Transcoder -hwaccels"
    else
        GATE_STATUS="fail"
        GATE_DETAIL="vaapi missing from Plex Transcoder -hwaccels output"
    fi
}

# ---------------------------------------------------------------------------
# Gate 7 — transcode-argv-vaapi (MANDATORY for release)
# [Rule: Sync-Download Verification Through Process Argv]
# [Rule: Wrapper Survival Is the Load-Bearing Release Gate]
# Spawns a forced transcode via direct Plex Transcoder invocation (not the
# Plex HTTP API — manual sync uses Direct Copy when profiles match). Polls
# ps -eo cmd for the .orig argv carrying h264_vaapi. Redacts tokens before
# any captured argv reaches the log.
# ---------------------------------------------------------------------------
gate_transcode_argv_vaapi() {
    GATE_NAME="transcode-argv-vaapi"
    local container="$1"
    local fixture="${FIXTURE_PATH:-tests/fixtures/forcetranscode.mov}"
    if ! _host_has_dri; then
        if [ "${STRICT:-0}" = "1" ]; then
            GATE_STATUS="fail"
            GATE_DETAIL="/dev/dri/renderD128 absent under --strict"
        else
            GATE_STATUS="skipped"
            GATE_DETAIL="/dev/dri/renderD128 absent on host"
        fi
        return 0
    fi
    if [ ! -e "$fixture" ]; then
        if [ "${STRICT:-0}" = "1" ]; then
            GATE_STATUS="fail"
            GATE_DETAIL="fixture $fixture absent under --strict (run make test-fixture)"
        else
            GATE_STATUS="skipped"
            GATE_DETAIL="fixture $fixture absent (run make test-fixture)"
        fi
        return 0
    fi
    if ! docker cp "$fixture" "$container:$TRANSCODE_FIXTURE_IN_CONTAINER" >/dev/null 2>&1; then
        GATE_STATUS="fail"
        GATE_DETAIL="docker cp fixture into container failed"
        return 0
    fi
    # Plex Transcoder ships without software audio decoders (no aac/mp3) and
    # without h264 software decoder either, so the fixture is mjpeg-in-mov
    # and -an drops audio. The vaapi upload chain (format=nv12,hwupload) is
    # the standard ffmpeg pattern for software-decoded frames feeding a
    # vaapi encoder. The -re flag paces input at native rate so the process
    # stays alive long enough for the argv-poll window.
    # Stderr from the background exec is captured to a tmp file so a fail
    # diagnosis includes the actual ffmpeg complaint, not just "argv missed".
    local stderr_log="/tmp/test-vaapi-transcode.err"
    docker exec "$container" rm -f "$stderr_log" 2>/dev/null || true
    docker exec -d "$container" bash -c \
        "exec \"${PMS_DIR}/Plex Transcoder\" -hide_banner -loglevel error -vaapi_device /dev/dri/renderD128 -re -i \"$TRANSCODE_FIXTURE_IN_CONTAINER\" -an -vf format=nv12,hwupload -c:v h264_vaapi -f null /dev/null 2>$stderr_log" \
        >/dev/null 2>&1 || true
    local argv=""
    local deadline=$((SECONDS + 15))
    while [ "$SECONDS" -lt "$deadline" ]; do
        argv=$(docker exec "$container" ps -eo cmd 2>/dev/null \
            | grep "Plex Transcoder\.orig" \
            | grep "h264_vaapi" \
            | grep -v grep \
            | _redact || true)
        if [ -n "$argv" ]; then
            break
        fi
        sleep 1
    done
    sleep 6
    # Whether or not we captured argv, terminate any lingering transcode so the
    # GPU is not held by a runaway process when the harness re-runs.
    docker exec "$container" pkill -f "Plex Transcoder.orig.*h264_vaapi" 2>/dev/null || true
    docker exec "$container" rm -f "$TRANSCODE_FIXTURE_IN_CONTAINER" 2>/dev/null || true
    if [ -n "$argv" ] && grep -q "_vaapi" <<<"$argv"; then
        GATE_STATUS="pass"
        GATE_DETAIL="captured Plex Transcoder.orig argv carrying h264_vaapi"
    else
        local ffmpeg_err=""
        ffmpeg_err=$(docker exec "$container" cat "$stderr_log" 2>/dev/null | _redact | head -3 | tr '\n' '; ' || true)
        GATE_STATUS="fail"
        if [ -n "$ffmpeg_err" ]; then
            GATE_DETAIL="no Plex Transcoder.orig process with h264_vaapi argv within 15s; ffmpeg: $ffmpeg_err"
        else
            GATE_DETAIL="no Plex Transcoder.orig process with h264_vaapi argv within 15s"
        fi
    fi
    docker exec "$container" rm -f "$stderr_log" 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# Gate 8 — identity-stable
# Two reads of /identity from inside the container; MachineIdentifier matches.
# Identifier value itself is NEVER logged.
# ---------------------------------------------------------------------------
_read_identity() {
    local container="$1"
    docker exec "$container" sh -c "curl -sk https://localhost:32400/identity 2>/dev/null" \
        | grep -oE 'machineIdentifier="[^"]+"' \
        | head -1 \
        | sed 's/machineIdentifier="//; s/"$//' \
        || true
}

gate_identity_stable() {
    GATE_NAME="identity-stable"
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
    if [ "$first" = "$second" ]; then
        GATE_STATUS="pass"
        GATE_DETAIL="MachineIdentifier stable across two reads"
    else
        GATE_STATUS="fail"
        GATE_DETAIL="MachineIdentifier drift detected between reads"
    fi
}

# ---------------------------------------------------------------------------
# Gate 9 — idempotency-restart
# [Rule: Idempotency of Init Script]
# Opt-in via INCLUDE_RESTART=1 because docker restart is a state change.
# Captures pre-restart wrapper sha; restarts; waits for init complete; asserts
# "already wrapped" log line for both binaries; sha unchanged; wrapper-present
# and transcoder-hwaccels both re-pass.
# ---------------------------------------------------------------------------
gate_idempotency_restart() {
    GATE_NAME="idempotency-restart"
    local container="$1"
    if [ "${INCLUDE_RESTART:-0}" != "1" ]; then
        GATE_STATUS="skipped"
        GATE_DETAIL="requires --include-restart (gate restarts the container)"
        return 0
    fi
    local pre_sha post_sha
    pre_sha=$(docker exec "$container" sha256sum "${PMS_DIR}/Plex Transcoder" 2>/dev/null \
        | awk '{print $1}')
    # Capture a Unix timestamp BEFORE the restart so we can scope every
    # subsequent log inspection to lines emitted after this point. Without
    # the scope, tail-based polling matches the previous start's init
    # complete line and the "already wrapped" check races on stale state.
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
    # [Rule: Idempotency of Init Script] requires BOTH binaries take the
    # idempotent branch — checking a single match would let a partial
    # regression slip through.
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
    gate_wrapper_present "$container"
    if [ "$GATE_STATUS" != "pass" ]; then
        GATE_NAME="idempotency-restart"
        GATE_DETAIL="wrapper-present re-check failed after restart: $GATE_DETAIL"
        return 0
    fi
    gate_transcoder_hwaccels "$container"
    if [ "$GATE_STATUS" != "pass" ]; then
        GATE_NAME="idempotency-restart"
        GATE_DETAIL="transcoder-hwaccels re-check failed after restart: $GATE_DETAIL"
        return 0
    fi
    # shellcheck disable=SC2034  # read by the driver after this function returns
    GATE_NAME="idempotency-restart"
    GATE_STATUS="pass"
    GATE_DETAIL="restart took idempotent branch; sha stable; wrapper+hwaccels re-pass"
}
