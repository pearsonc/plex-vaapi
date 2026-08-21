#!/usr/bin/env bats
# CLI behaviour suite for scripts/test-vaapi.sh.
#
# Asserts exit codes and short-circuit behaviour without exercising the
# gate library against a real container, with one exception: the
# image-absent test runs the driver against a definitely-missing image to
# verify the prereq abort path. That run never touches a real container —
# the prereq fails on docker image inspect and the run terminates before
# gate_container_running fires.

REPO_ROOT="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"
DRIVER="$REPO_ROOT/scripts/test-vaapi.sh"

@test "--strict without --include-restart exits 64 with usage text" {
    run bash "$DRIVER" --strict
    [ "$status" -eq 64 ]
    echo "$output" | grep -qF "requires --include-restart"
}

@test "unknown flag exits 64 with usage text" {
    run bash "$DRIVER" --definitely-not-a-real-flag
    [ "$status" -eq 64 ]
    echo "$output" | grep -qF "unknown flag"
}

@test "--help exits 0 with usage text describing the classification" {
    run bash "$DRIVER" --help
    [ "$status" -eq 0 ]
    echo "$output" | grep -qF "Usage:"
    echo "$output" | grep -qF "--container"
    echo "$output" | grep -qF "--strict"
    echo "$output" | grep -qF "--include-restart"
    # Classification documented in --help so users understand which gates
    # affect the exit code.
    echo "$output" | grep -qF "required"
    echo "$output" | grep -qF "advisory"
    echo "$output" | grep -qF "prereq"
}

@test "image-absent aborts after image-present with aborted_after set" {
    local out_path missing_image
    out_path="$REPO_ROOT/logs/harness-cli-image-absent-$$.json"
    missing_image="plex-vaapi-amdgpu:does-not-exist-$$"

    run bash "$DRIVER" \
        --image "$missing_image" \
        --output "$out_path" \
        --json-only
    # Exit code 1 — prereq failure short-circuits, abort_after set.
    [ "$status" -eq 1 ]
    [ -s "$out_path" ]
    # aborted_after carries the prereq failure name verbatim.
    [ "$(jq -r '.aborted_after' "$out_path")" = "image-present failed" ]
    # gates array contains only the failing prereq.
    [ "$(jq -r '.gates | length' "$out_path")" -eq 1 ]
    [ "$(jq -r '.gates[0].gate' "$out_path")"   = "image-present" ]
    [ "$(jq -r '.gates[0].type' "$out_path")"   = "prereq" ]
    [ "$(jq -r '.gates[0].status' "$out_path")" = "fail" ]
    # required_failed is zero — no required gate was reached — but the
    # exit code is still non-zero because the run aborted.
    [ "$(jq -r '.summary.required_failed' "$out_path")" -eq 0 ]
    rm -f "$out_path"
}
