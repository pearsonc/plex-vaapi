#!/usr/bin/env bats
# Idempotency suite for custom-cont-init.d/50-vaapi-amdgpu.sh.
#
# Exercises the wrap → restart → already-wrapped path against a dedicated
# container so the running production container is never touched. The suite
# proves the wrappers survive a restart byte-for-byte and that the init log
# carries the idempotency-branch markers on the second start.

CONTAINER="plex-vaapi-bats-idemp-$$"
IMAGE="${IMAGE:-plex-vaapi-amdgpu:latest}"
INIT_SCRIPT_EXITED='50-vaapi-amdgpu.sh: exited'
INIT_COMPLETE='[vaapi-amdgpu] init complete'
ALREADY_WRAPPED_MARKER='[vaapi-amdgpu] /usr/lib/plexmediaserver/Plex'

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

wait_for_marker_since() {
    local container="$1"
    local since="$2"
    local marker="$3"
    local timeout="${4:-60}"
    local deadline=$((SECONDS + timeout))
    while [ "$SECONDS" -lt "$deadline" ]; do
        if docker logs --since "$since" "$container" 2>&1 | grep -qF "$marker"; then
            return 0
        fi
        sleep 1
    done
    return 1
}

setup_file() {
    if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
        skip "image $IMAGE not present; run make build first"
    fi
    if [ ! -e /dev/dri/renderD128 ]; then
        skip "/dev/dri/renderD128 not available on host; idempotency suite needs GPU passthrough"
    fi
    docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
    docker run -d --rm \
        --name "$CONTAINER" \
        --tmpfs /transcode:size=512m \
        --tmpfs /config:size=256m \
        --device /dev/dri:/dev/dri \
        -e VERSION=docker \
        -e PUID=1000 -e PGID=1000 \
        "$IMAGE" >/dev/null
    if ! wait_for_init_script_exit "$CONTAINER" 60; then
        docker logs "$CONTAINER" >&2 || true
        docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
        return 1
    fi
}

teardown_file() {
    docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
}

@test "first start logs wrap for both Plex binaries" {
    run docker logs "$CONTAINER"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qF "[vaapi-amdgpu] wrapped /usr/lib/plexmediaserver/Plex Transcoder"
    echo "$output" | grep -qF "[vaapi-amdgpu] wrapped /usr/lib/plexmediaserver/Plex Media Server"
    echo "$output" | grep -qF "$INIT_COMPLETE"
}

@test "wrapper sha256 stable across docker restart" {
    local pre_transcoder pre_pms post_transcoder post_pms since_ts
    pre_transcoder=$(docker exec "$CONTAINER" sha256sum "/usr/lib/plexmediaserver/Plex Transcoder" | awk '{print $1}')
    pre_pms=$(docker exec "$CONTAINER" sha256sum "/usr/lib/plexmediaserver/Plex Media Server" | awk '{print $1}')

    # [Rule: Cross-Restart Log Inspection Uses Pre-Restart Timestamp]
    # Capture a Unix timestamp before the state change so the post-restart
    # marker wait scopes its log read to lines emitted by the restart we
    # just performed, not the previous lifecycle's already-wrapped lines
    # (which a tail or relative "180s" window would also match).
    since_ts=$(date -u +%s)
    echo "$since_ts" > "$BATS_FILE_TMPDIR/restart_ts"
    docker restart "$CONTAINER" >/dev/null
    wait_for_marker_since "$CONTAINER" "$since_ts" "already wrapped" 60

    post_transcoder=$(docker exec "$CONTAINER" sha256sum "/usr/lib/plexmediaserver/Plex Transcoder" | awk '{print $1}')
    post_pms=$(docker exec "$CONTAINER" sha256sum "/usr/lib/plexmediaserver/Plex Media Server" | awk '{print $1}')

    [ -n "$pre_transcoder" ]
    [ "$pre_transcoder" = "$post_transcoder" ]
    [ "$pre_pms" = "$post_pms" ]
}

@test "restart log shows already wrapped for both binaries (idempotency branch taken)" {
    local since_ts recent
    since_ts=$(cat "$BATS_FILE_TMPDIR/restart_ts")
    recent=$(docker logs --since "$since_ts" "$CONTAINER" 2>&1)
    echo "$recent" | grep -qF "$ALREADY_WRAPPED_MARKER Transcoder already wrapped"
    echo "$recent" | grep -qF "$ALREADY_WRAPPED_MARKER Media Server already wrapped"
}

@test ".orig siblings present and ELF after restart" {
    docker exec "$CONTAINER" test -e "/usr/lib/plexmediaserver/Plex Transcoder.orig"
    docker exec "$CONTAINER" test -e "/usr/lib/plexmediaserver/Plex Media Server.orig"
    local magic
    magic=$(docker exec "$CONTAINER" sh -c \
        "head -c 4 \"/usr/lib/plexmediaserver/Plex Transcoder.orig\" | od -An -t x1" \
        | tr -d ' \n')
    [ "$magic" = "7f454c46" ]
    magic=$(docker exec "$CONTAINER" sh -c \
        "head -c 4 \"/usr/lib/plexmediaserver/Plex Media Server.orig\" | od -An -t x1" \
        | tr -d ' \n')
    [ "$magic" = "7f454c46" ]
}
