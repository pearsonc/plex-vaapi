#!/usr/bin/env bats
# Prerequisite-skip suite for custom-cont-init.d/50-vaapi-amdgpu.sh.
#
# Exercises the three skip branches the init script offers when its
# prerequisites are missing: GPU not passed through, Mesa bundle absent,
# musl bundle absent. Each test stands up its own ephemeral container and
# inspects the init log for the expected skip message and the absence of
# wrap log lines.

IMAGE="${IMAGE:-plex-vaapi-amdgpu:latest}"
INIT_SCRIPT_EXITED='50-vaapi-amdgpu.sh: exited'

wait_for_init_script_exit() {
    local container="$1"
    local timeout="${2:-60}"
    local deadline=$((SECONDS + timeout))
    while [ "$SECONDS" -lt "$deadline" ]; do
        if docker logs "$container" 2>&1 | grep -qF "$INIT_SCRIPT_EXITED"; then
            return 0
        fi
        sleep 1
    done
    return 1
}

start_container() {
    local container_name="$1"
    shift
    docker rm -f "$container_name" >/dev/null 2>&1 || true
    docker run -d --rm \
        --name "$container_name" \
        --tmpfs /transcode:size=512m \
        --tmpfs /config:size=256m \
        -e VERSION=docker \
        -e PUID=1000 -e PGID=1000 \
        "$@" \
        "$IMAGE" >/dev/null
}

cleanup_container() {
    docker rm -f "$1" >/dev/null 2>&1 || true
}

setup_file() {
    if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
        skip "image $IMAGE not present; run make build first"
    fi
}

@test "no /dev/dri device — init logs GPU-not-found skip; no wrap lines" {
    local name="plex-vaapi-bats-no-gpu-$$"
    start_container "$name"
    wait_for_init_script_exit "$name" 60
    run docker logs "$name"
    cleanup_container "$name"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qF "/dev/dri/renderD128 not found"
    ! echo "$output" | grep -qF "[vaapi-amdgpu] wrapped"
}

@test "Mesa bundle masked with tmpfs — init logs Mesa-missing skip; no wrap lines" {
    local name="plex-vaapi-bats-no-mesa-$$"
    start_container "$name" \
        --device /dev/dri:/dev/dri \
        --tmpfs /vaapi-amdgpu/dri:size=1m
    wait_for_init_script_exit "$name" 60
    run docker logs "$name"
    cleanup_container "$name"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qF "Mesa VA driver missing"
    ! echo "$output" | grep -qF "[vaapi-amdgpu] wrapped"
}

@test "musl bundle masked with tmpfs — init logs musl-missing skip; no wrap lines" {
    local name="plex-vaapi-bats-no-musl-$$"
    start_container "$name" \
        --device /dev/dri:/dev/dri \
        --tmpfs /vaapi-amdgpu/lib:size=1m
    wait_for_init_script_exit "$name" 60
    run docker logs "$name"
    cleanup_container "$name"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qF "Alpine musl missing"
    ! echo "$output" | grep -qF "[vaapi-amdgpu] wrapped"
}
