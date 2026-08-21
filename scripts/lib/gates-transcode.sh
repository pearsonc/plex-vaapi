#!/usr/bin/env bash
# Transcode-path gates: vainfo-profiles, transcoder-hwaccels, transcode-argv-vaapi.
# Sourced by gates.sh; do not invoke directly.

# Helper — deny-by-default extraction of safe tokens from a captured argv.
# Retains only the codec flag carrying _vaapi, the -vaapi_device pair with
# its render-node path, and a fixture basename match. Everything else
# (env-derived paths, X-Plex-Token query strings, MachineIdentifier headers
# Plex Transcoder argv has been observed to carry under certain spawn paths)
# is dropped. The gate's pass/fail signal still works because the retained
# codec token preserves the `_vaapi` substring this gate asserts.
# [Rule: No Secrets in Repo]
_extract_safe_argv() {
    awk '
        {
            out = ""
            for (i = 1; i <= NF; i++) {
                tok = $i
                if (tok ~ /_vaapi$/)                     { out = out " " tok; continue }
                if (tok == "-vaapi_device")              { out = out " " tok; continue }
                if (tok ~ /^\/dev\/dri\/renderD[0-9]+$/) { out = out " " tok; continue }
                if (tok ~ /test-vaapi-fixture\.mov$/)    { out = out " test-vaapi-fixture.mov"; continue }
            }
            sub(/^ /, "", out)
            if (length(out) > 0) print out
        }
    '
}

# ---------------------------------------------------------------------------
# Gate 5 — vainfo-profiles (required)
# Skips when /dev/dri is absent on the host (CI hosted runner case); fails
# when the bundled vainfo binary is missing post-build (regression — the
# Dockerfile bundles vainfo via [Rule: vainfo Bundled Through musl Loader]).
# ---------------------------------------------------------------------------
gate_vainfo_profiles() {
    GATE_NAME="vainfo-profiles"
    GATE_TYPE="required"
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
    local vainfo_bin="/vaapi-amdgpu/bin/vainfo"
    if ! docker exec "$container" test -x "$vainfo_bin" 2>/dev/null; then
        # Missing post-build is a regression — the Dockerfile bundles vainfo.
        # No longer a tolerated skip. [Rule: vainfo Bundled Through musl Loader]
        GATE_STATUS="fail"
        GATE_DETAIL="$vainfo_bin not present in image (Dockerfile regression — re-run make build)"
        return 0
    fi
    # vainfo from Alpine is musl-linked. The base image is glibc, so the bundle
    # is invoked through the musl loader at /vaapi-amdgpu/lib/ld-musl-x86_64.so.1
    # per [Rule: vainfo Bundled Through musl Loader].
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
# Gate 6 — transcoder-hwaccels (required)
# Plex Transcoder responds to -hwaccels like a vintage-matched ffmpeg.
# ---------------------------------------------------------------------------
gate_transcoder_hwaccels() {
    GATE_NAME="transcoder-hwaccels"
    GATE_TYPE="required"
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
# Gate 7 — transcode-argv-vaapi (required)
# [Rule: Sync-Download Verification Through Process Argv]
# [Rule: Wrapper Survival Is the Load-Bearing Release Gate]
# [Rule: Plex Transcoder Decoder Shape]
# Spawns a forced transcode via direct Plex Transcoder invocation (not the
# Plex HTTP API — manual sync uses Direct Copy when profiles match). Polls
# ps -eo cmd for the .orig argv carrying h264_vaapi. Argv is filtered through
# _extract_safe_argv (deny-by-default) before any value can reach the log.
# ---------------------------------------------------------------------------
gate_transcode_argv_vaapi() {
    GATE_NAME="transcode-argv-vaapi"
    GATE_TYPE="required"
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
            | _extract_safe_argv || true)
        if [ -n "$argv" ]; then
            break
        fi
        sleep 1
    done
    sleep 6
    # Always clean up: terminate any lingering transcode so the GPU is not
    # held by a runaway process when the harness re-runs.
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
