#!/usr/bin/env bash
# Generate a deterministic MJPEG fixture for the smoke-test harness.
#
# The fixture is MJPEG-in-MOV rather than H.264 because Plex Transcoder ships
# without any H.264 decoder (only h264_vaapi and h264_nvenc encoders). MJPEG
# is present in Plex Transcoder's decoder list across every variant of the
# linuxserver/plex base image, so feeding MJPEG to a -c:v h264_vaapi encode
# is the most portable way to exercise the vaapi encode path end-to-end.
#
# Uses host ffmpeg's lavfi synthetic source — Plex Transcoder lacks lavfi
# (Phase 1 finding), so the fixture must be produced by host ffmpeg and
# copied into the container at test time.
#
# Idempotent: re-running against an existing fixture is a no-op unless --force.

set -eu

OUTPUT="${OUTPUT:-tests/fixtures/forcetranscode.mov}"
DURATION=5
SIZE="1280x720"
RATE=30
FORCE=0

usage() {
    cat <<EOF
Usage: ${0##*/} [flags]

Flags:
  --output <path>   Output fixture path (default: $OUTPUT)
  --duration <s>    Duration in seconds (default: $DURATION)
  --size <WxH>      Resolution (default: $SIZE)
  --rate <fps>      Frame rate (default: $RATE)
  --force           Overwrite an existing fixture.
  -h, --help        Show this help.

Requires host ffmpeg with libx264 and the lavfi demuxer. Plex Transcoder
itself cannot generate the fixture — it is built without lavfi.
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --output)   OUTPUT="$2"; shift 2 ;;
        --duration) DURATION="$2"; shift 2 ;;
        --size)     SIZE="$2"; shift 2 ;;
        --rate)     RATE="$2"; shift 2 ;;
        --force)    FORCE=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        *)
            echo "ERROR: unknown flag: $1" >&2
            usage >&2
            exit 64
            ;;
    esac
done

if ! command -v ffmpeg >/dev/null 2>&1; then
    cat >&2 <<EOF
ERROR: host ffmpeg not found on PATH.

Install with your package manager (e.g. 'sudo apt install ffmpeg' on
Debian/Ubuntu, 'brew install ffmpeg' on macOS). A static build from
https://johnvansickle.com/ffmpeg/ also works.
EOF
    exit 69
fi

mkdir -p "$(dirname "$OUTPUT")"

if [ -e "$OUTPUT" ] && [ "$FORCE" -ne 1 ]; then
    echo "fixture already present at $OUTPUT (use --force to regenerate)"
    exit 0
fi

if ! ffmpeg -hide_banner -encoders 2>/dev/null | grep -qw "mjpeg"; then
    echo "ERROR: host ffmpeg lacks the mjpeg encoder." >&2
    exit 69
fi

ffmpeg -y -hide_banner -loglevel error \
    -f lavfi -i "testsrc=duration=${DURATION}:size=${SIZE}:rate=${RATE}" \
    -f lavfi -i "sine=frequency=440:duration=${DURATION}" \
    -c:v mjpeg -q:v 5 -pix_fmt yuvj420p \
    -c:a aac -b:a 96k \
    -f mov \
    "$OUTPUT"

bytes=$(stat -c '%s' "$OUTPUT" 2>/dev/null || stat -f '%z' "$OUTPUT")
echo "generated $OUTPUT (${bytes} bytes, ${DURATION}s ${SIZE}@${RATE}fps, codec=mjpeg)"
