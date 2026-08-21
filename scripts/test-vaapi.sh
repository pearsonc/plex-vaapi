#!/usr/bin/env bash
# Smoke-test driver for plex-vaapi.
# Runs an ordered list of gates against a running container, emits a JSON
# results file, and exits zero unless a required gate failed or strict mode
# was passed alongside a skipped gate.
#
# [Rule: Wrapper Survival Is the Load-Bearing Release Gate] The wrapper-present,
# vainfo-profiles, transcoder-hwaccels, transcode-argv-vaapi, and
# idempotency-restart gates together encode the project rule. Each is typed
# `required`; any required failure forces a non-zero exit code.
# See docs/test-harness-schema.md for the consumer contract.

set -u
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
readonly REPO_DIR
readonly LIB_PATH="$SCRIPT_DIR/lib/gates.sh"

# Defaults — overridable via flags or environment.
CONTAINER="${CONTAINER:-plex-vaapi}"
IMAGE="${IMAGE:-plex-vaapi-amdgpu:latest}"
FIXTURE_PATH="${FIXTURE_PATH:-tests/fixtures/forcetranscode.mov}"
OUTPUT_PATH="${OUTPUT:-}"
STRICT="0"
JSON_ONLY="0"
INCLUDE_RESTART="0"

# Human-output column widths. Shared between the header and the per-row
# format strings so a column-width change does not drift the two formats.
readonly COL_GATE=26
readonly COL_STATUS=8
readonly COL_TYPE=10
readonly COL_TIME=7

usage() {
    cat <<EOF
Usage: ${0##*/} [flags]

Flags:
  --container <name>     Container to test (default: $CONTAINER)
  --image <name:tag>     Image tag the container should be using
                         (default: $IMAGE)
  --fixture <path>       Path to the test fixture on the host
                         (default: $FIXTURE_PATH)
  --output <path>        Where to write the JSON report
                         (default: logs/test-vaapi-<timestamp>.json)
  --strict               Treat skipped gates as failures. Requires
                         --include-restart to be set explicitly so that
                         a strict run does not silently restart the
                         container under test.
  --include-restart      Run the idempotency-restart gate, which performs
                         docker restart on the target container. Off by
                         default to protect long-running containers.
  --json-only            Suppress the human-readable summary on stdout.
  -h, --help             Show this help.

Exit codes:
  0    All required gates passed; no prereq aborted the run; under --strict,
       no skipped gates either.
  1    A required gate failed, a prereq aborted the run, or --strict and a
       gate was skipped.
  64   Usage error (unknown flag, --strict without --include-restart).
  66   Gate library not readable at $LIB_PATH.
  69   A required tool (docker, jq, awk, sed, grep) is missing.

Gate classification (drives the exit code):
  prereq      Failure short-circuits the rest of the run. Image and
              container existence checks. Listed as aborted_after in
              the JSON report when triggered.
  required   Failure forces a non-zero exit. Wrapper survival, vainfo
              profiles, transcoder hwaccels, the forced-transcode argv
              proof, and idempotency-restart are required.
  advisory    Failure is reported but does not block the exit code.
              Init-log cleanliness and identity stability are advisory.

Environment variables (override defaults; flags win over env):
  CONTAINER, IMAGE, FIXTURE_PATH, OUTPUT, STRICT, INCLUDE_RESTART

The Bash 5+ EPOCHREALTIME builtin is required for per-gate elapsed-time
measurement; running under Bash 4 prints garbage timing without failing
the gates themselves.
EOF
}

# --- Argument parsing ------------------------------------------------------
while [ "$#" -gt 0 ]; do
    case "$1" in
        --container)        CONTAINER="$2"; shift 2 ;;
        --image)            IMAGE="$2"; shift 2 ;;
        --fixture)          FIXTURE_PATH="$2"; shift 2 ;;
        --output)           OUTPUT_PATH="$2"; shift 2 ;;
        --strict)           STRICT="1"; shift ;;
        --include-restart)  INCLUDE_RESTART="1"; shift ;;
        --json-only)        JSON_ONLY="1"; shift ;;
        -h|--help)          usage; exit 0 ;;
        *)
            echo "ERROR: unknown flag: $1" >&2
            usage >&2
            exit 64
            ;;
    esac
done

export CONTAINER IMAGE FIXTURE_PATH STRICT INCLUDE_RESTART

# --- Prerequisite checks ---------------------------------------------------
if [ "$STRICT" = "1" ] && [ "$INCLUDE_RESTART" != "1" ]; then
    cat >&2 <<EOF
ERROR: --strict requires --include-restart to be set explicitly.

Under --strict every skipped gate becomes a failure; the
idempotency-restart gate defaults to skipped to protect production
containers from an unexpected docker restart. Pass --include-restart
to opt in, or drop --strict.
EOF
    exit 64
fi

for tool in docker jq awk sed grep; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: required tool '$tool' not found on PATH" >&2
        exit 69
    fi
done

if [ ! -r "$LIB_PATH" ]; then
    echo "ERROR: gate library $LIB_PATH not readable" >&2
    exit 66
fi
# shellcheck source=lib/gates.sh
. "$LIB_PATH"

# --- Output paths ----------------------------------------------------------
timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
if [ -z "$OUTPUT_PATH" ]; then
    OUTPUT_PATH="${REPO_DIR}/logs/test-vaapi-${timestamp}.json"
fi
mkdir -p "$(dirname "$OUTPUT_PATH")"

run_started_iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# --- Gate dispatch ---------------------------------------------------------
GATES=(
    gate_image_present
    gate_container_running
    gate_init_log_clean
    gate_wrapper_present
    gate_vainfo_profiles
    gate_transcoder_hwaccels
    gate_transcode_argv_vaapi
    gate_identity_stable
    gate_idempotency_restart
)

results_json='[]'
abort_after=""

print_human() {
    if [ "$JSON_ONLY" = "1" ]; then
        return 0
    fi
    printf '%-*s %-*s %-*s %*sms  %s\n' \
        "$COL_GATE"   "$1" \
        "$COL_STATUS" "$2" \
        "$COL_TYPE"   "$3" \
        "$((COL_TIME - 2))" "$4" \
        "$5"
}

if [ "$JSON_ONLY" != "1" ]; then
    printf '%-*s %-*s %-*s %*s  %s\n' \
        "$COL_GATE"   "GATE" \
        "$COL_STATUS" "STATUS" \
        "$COL_TYPE"   "TYPE" \
        "$COL_TIME"   "TIME" \
        "DETAIL"
    printf '%-*s %-*s %-*s %*s  %s\n' \
        "$COL_GATE"   "--------------------------" \
        "$COL_STATUS" "--------" \
        "$COL_TYPE"   "----------" \
        "$COL_TIME"   "-------" \
        "-------------------------"
fi

# Elapsed-time measurement via Bash 5+ EPOCHREALTIME — the builtin gives a
# string like "1685295600.123456" (seconds with microsecond precision); the
# dot-removed value divided by 1000 yields milliseconds without forking
# date. Falls back gracefully under Bash 4 because the parameter expansion
# produces an empty string the arithmetic substitution treats as zero.
_now_ms() {
    local t="${EPOCHREALTIME:-0}"
    echo $(( ${t/./} / 1000 ))
}

run_gate() {
    local gate_func="$1"
    GATE_NAME=""; GATE_STATUS=""; GATE_DETAIL=""; GATE_TYPE=""
    local start_ms end_ms elapsed_ms
    start_ms="$(_now_ms)"
    "$gate_func" "$CONTAINER"
    end_ms="$(_now_ms)"
    elapsed_ms=$((end_ms - start_ms))
    local entry
    entry=$(jq -cn \
        --arg gate "$GATE_NAME" \
        --arg status "$GATE_STATUS" \
        --arg type "$GATE_TYPE" \
        --arg detail "$GATE_DETAIL" \
        --argjson elapsed "$elapsed_ms" \
        '{gate: $gate, status: $status, type: $type, detail: $detail, elapsed_ms: $elapsed}')
    results_json=$(jq -c --argjson e "$entry" '. + [$e]' <<<"$results_json")
    print_human "$GATE_NAME" "$GATE_STATUS" "$GATE_TYPE" "$elapsed_ms" "$GATE_DETAIL"
}

for gate_func in "${GATES[@]}"; do
    run_gate "$gate_func"
    # Prereq failure short-circuits the remaining gates because every other
    # gate's failure path would say the same thing.
    if [ "$GATE_TYPE" = "prereq" ] && [ "$GATE_STATUS" = "fail" ]; then
        abort_after="$GATE_NAME failed"
        break
    fi
done

run_completed_iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# --- Final JSON assembly ---------------------------------------------------
final_json=$(jq -n \
    --arg started "$run_started_iso" \
    --arg completed "$run_completed_iso" \
    --arg container "$CONTAINER" \
    --arg image "$IMAGE" \
    --arg abort "$abort_after" \
    --argjson strict "$STRICT" \
    --argjson include_restart "$INCLUDE_RESTART" \
    --argjson gates "$results_json" \
    '{
        schema_version: 1,
        run_started_at: $started,
        run_completed_at: $completed,
        container: $container,
        image: $image,
        strict: ($strict == 1),
        include_restart: ($include_restart == 1),
        aborted_after: (if $abort == "" then null else $abort end),
        gates: $gates,
        summary: {
            total:           ($gates | length),
            passed:          ([$gates[] | select(.status=="pass")]    | length),
            failed:          ([$gates[] | select(.status=="fail")]    | length),
            skipped:         ([$gates[] | select(.status=="skipped")] | length),
            required_failed: ([$gates[] | select(.type=="required"  and .status=="fail")] | length),
            advisory_failed: ([$gates[] | select(.type=="advisory"  and .status=="fail")] | length)
        }
    }')

echo "$final_json" > "$OUTPUT_PATH"

# Maintain a stable "latest" alias for tooling that consumes the most recent
# run without needing to glob timestamps.
ln -sfn "$(basename "$OUTPUT_PATH")" "$(dirname "$OUTPUT_PATH")/test-vaapi-latest.json"

# --- Exit code -------------------------------------------------------------
required_failed="$(jq -r '.summary.required_failed' <<<"$final_json")"
advisory_failed="$(jq -r '.summary.advisory_failed' <<<"$final_json")"
skipped="$(jq -r '.summary.skipped' <<<"$final_json")"
passed="$(jq -r '.summary.passed' <<<"$final_json")"
failed="$(jq -r '.summary.failed' <<<"$final_json")"

exit_code=0
if [ "$required_failed" -gt 0 ]; then
    exit_code=1
fi
if [ -n "$abort_after" ]; then
    # Prereq failure short-circuited the run — the harness could not even
    # check the load-bearing gates. Treat as failure regardless of strict.
    exit_code=1
fi
if [ "$STRICT" = "1" ] && [ "$skipped" -gt 0 ]; then
    exit_code=1
fi

if [ "$JSON_ONLY" != "1" ]; then
    echo ""
    echo "Summary: passed=$passed failed=$failed (required_failed=$required_failed advisory_failed=$advisory_failed) skipped=$skipped strict=$STRICT include_restart=$INCLUDE_RESTART"
    echo "Report:  $OUTPUT_PATH"
    if [ -n "$abort_after" ]; then
        echo "Aborted: $abort_after"
    fi
fi

exit "$exit_code"
