#!/usr/bin/env bash
# Prerequisite gates: image-present, container-running, init-log-clean.
# Sourced by gates.sh; do not invoke directly.

# ---------------------------------------------------------------------------
# Gate 1 — image-present (prereq)
# A prereq failure short-circuits the remaining gates because every other
# gate's failure path would say the same thing.
# ---------------------------------------------------------------------------
gate_image_present() {
    GATE_NAME="image-present"
    GATE_TYPE="prereq"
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
# Gate 2 — container-running (prereq)
# Starts the container if it exists but is stopped; fails if it does not
# exist or is running a different image than $IMAGE. Captures INIT_START_TS
# before any state change so gate_init_log_clean can scope its log read.
# ---------------------------------------------------------------------------
gate_container_running() {
    GATE_NAME="container-running"
    GATE_TYPE="prereq"
    local container="$1"
    local image="${IMAGE:-plex-vaapi-amdgpu:latest}"
    INIT_START_TS=$(date -u +%s)
    local state
    state=$(docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null || echo "missing")
    if [ "$state" = "missing" ]; then
        GATE_STATUS="fail"
        GATE_DETAIL="container $container does not exist (run docker compose up -d first)"
        return 0
    fi
    # Image-container match — a built image that does not match the running
    # container is the classic "edited but not deployed" trap. Either the
    # operator forgot make build, or forgot docker compose up -d after
    # building. Either way the harness must refuse to proceed.
    local running_image
    running_image=$(docker inspect -f '{{.Config.Image}}' "$container" 2>/dev/null || echo "")
    if [ -n "$running_image" ] && [ "$running_image" != "$image" ]; then
        GATE_STATUS="fail"
        GATE_DETAIL="container $container is running image $running_image, expected $image (recreate via docker compose up -d --force-recreate)"
        return 0
    fi
    if [ "$state" = "true" ]; then
        GATE_STATUS="pass"
        GATE_DETAIL="container $container already running on $running_image"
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
# Gate 3 — init-log-clean (advisory)
# Asserts init complete present and no [ERROR] lines since INIT_START_TS.
# Scoping by Unix timestamp avoids the previous-lifecycle race tail-based
# polling has. [Rule: Cross-Restart Log Inspection Uses Pre-Restart Timestamp]
# Advisory because a stray [ERROR] line in the init log is a quality signal
# but should not block a release on its own.
# ---------------------------------------------------------------------------
gate_init_log_clean() {
    GATE_NAME="init-log-clean"
    GATE_TYPE="advisory"
    local container="$1"
    local log
    if [ -n "$INIT_START_TS" ]; then
        log=$(docker logs --since "$INIT_START_TS" "$container" 2>&1)
    else
        log=$(_container_log_tail "$container" 200)
    fi
    if ! grep -qE "$INIT_COMPLETE_PATTERN" <<<"$log"; then
        GATE_STATUS="fail"
        GATE_DETAIL="init complete pattern absent since INIT_START_TS"
        return 0
    fi
    local error_count
    error_count=$(grep -c "\[ERROR\]" <<<"$log" || true)
    if [ "$error_count" -gt 0 ]; then
        GATE_STATUS="fail"
        GATE_DETAIL="$error_count [ERROR] lines in init log since INIT_START_TS"
        return 0
    fi
    GATE_STATUS="pass"
    GATE_DETAIL="init complete present; no [ERROR] lines"
}
