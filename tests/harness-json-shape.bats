#!/usr/bin/env bats
# Contract tests for the test-vaapi.sh JSON output shape.
#
# Pins the schema documented in docs/test-harness-schema.md. The Phase 3 CI
# workflow's harness-json-contract job runs this suite against a real
# harness run on a hosted runner; downstream consumers (Phase 4 release
# pipeline, Phase 5 drift detector) depend on the same contract.
#
# A schema_version bump is a breaking change for downstream consumers, so
# the version check below pins the integer literal — bumping the schema
# requires bumping this assertion in the same commit.

REPO_ROOT="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"
IMAGE="${IMAGE:-plex-vaapi-amdgpu:latest}"
CONTAINER="${CONTAINER:-plex-vaapi}"
FIXTURE_PATH="${FIXTURE_PATH:-tests/fixtures/forcetranscode.mov}"
JSON_PATH="$REPO_ROOT/logs/harness-json-shape-$$.json"

setup_file() {
    if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
        skip "image $IMAGE not present; run make build first"
    fi
    if ! docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null | grep -qF true; then
        skip "container $CONTAINER not running; bring it up before running this suite"
    fi
    if [ ! -e "$REPO_ROOT/$FIXTURE_PATH" ]; then
        skip "fixture $FIXTURE_PATH absent; run make test-fixture first"
    fi
    # Run the harness once; subsequent tests assert against the same output.
    # Exit code is ignored — the contract tests below probe the JSON shape,
    # not gate pass/fail. The suite skips earlier if the prereqs are absent.
    bash "$REPO_ROOT/scripts/test-vaapi.sh" \
        --container "$CONTAINER" \
        --image "$IMAGE" \
        --fixture "$REPO_ROOT/$FIXTURE_PATH" \
        --output "$JSON_PATH" \
        --json-only >/dev/null 2>&1 || true
    [ -s "$JSON_PATH" ]
}

teardown_file() {
    rm -f "$JSON_PATH"
}

@test "schema_version is 1" {
    [ "$(jq -r .schema_version "$JSON_PATH")" = "1" ]
}

@test "top-level fields are present and typed" {
    jq -e '
        (.schema_version | type == "number") and
        (.run_started_at | type == "string") and
        (.run_completed_at | type == "string") and
        (.container | type == "string") and
        (.image | type == "string") and
        (.strict | type == "boolean") and
        (.include_restart | type == "boolean") and
        (.aborted_after | type == "string" or . == null) and
        (.gates | type == "array") and
        (.summary | type == "object")
    ' "$JSON_PATH" >/dev/null
}

@test "gates array length is 9" {
    [ "$(jq -r '.gates | length' "$JSON_PATH")" -eq 9 ]
}

@test "gate name set matches the documented contract" {
    expected=$(printf '%s\n' \
        image-present container-running init-log-clean wrapper-present \
        vainfo-profiles transcoder-hwaccels transcode-argv-vaapi \
        identity-stable idempotency-restart | sort)
    actual=$(jq -r '.gates[].gate' "$JSON_PATH" | sort)
    [ "$expected" = "$actual" ]
}

@test "every gate has the documented per-gate fields" {
    bad=$(jq -r '.gates[] | select(
        (has("gate") and has("status") and has("type")
         and has("detail") and has("elapsed_ms")) | not
    ) | .gate // "<missing-gate-name>"' "$JSON_PATH")
    [ -z "$bad" ]
}

@test "every gate status is in pass|fail|skipped" {
    bad=$(jq -r '.gates[] | select(
        .status as $s | ["pass","fail","skipped"] | index($s) | not
    ) | .gate' "$JSON_PATH")
    [ -z "$bad" ]
}

@test "every gate type is in required|advisory|prereq" {
    bad=$(jq -r '.gates[] | select(
        .type as $t | ["required","advisory","prereq"] | index($t) | not
    ) | .gate' "$JSON_PATH")
    [ -z "$bad" ]
}

@test "required gates match the documented set" {
    expected=$(printf '%s\n' \
        wrapper-present vainfo-profiles transcoder-hwaccels \
        transcode-argv-vaapi idempotency-restart | sort)
    actual=$(jq -r '.gates[] | select(.type == "required") | .gate' "$JSON_PATH" | sort)
    [ "$expected" = "$actual" ]
}

@test "prereq gates match the documented set" {
    expected=$(printf '%s\n' image-present container-running | sort)
    actual=$(jq -r '.gates[] | select(.type == "prereq") | .gate' "$JSON_PATH" | sort)
    [ "$expected" = "$actual" ]
}

@test "advisory gates match the documented set" {
    expected=$(printf '%s\n' init-log-clean identity-stable | sort)
    actual=$(jq -r '.gates[] | select(.type == "advisory") | .gate' "$JSON_PATH" | sort)
    [ "$expected" = "$actual" ]
}

@test "summary carries the documented counters" {
    jq -e '
        .summary
        | (has("total")           and (.total           | type == "number"))
        and (has("passed")        and (.passed          | type == "number"))
        and (has("failed")        and (.failed          | type == "number"))
        and (has("skipped")       and (.skipped         | type == "number"))
        and (has("required_failed") and (.required_failed | type == "number"))
        and (has("advisory_failed") and (.advisory_failed | type == "number"))
    ' "$JSON_PATH" >/dev/null
}

@test "summary invariants hold" {
    jq -e '
        .summary
        | (.total == .passed + .failed + .skipped)
        and (.required_failed <= .failed)
        and (.advisory_failed <= .failed)
    ' "$JSON_PATH" >/dev/null
}
