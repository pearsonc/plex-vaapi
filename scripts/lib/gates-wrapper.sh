#!/usr/bin/env bash
# Wrapper-survival gate: gate_wrapper_present plus ELF/shebang helpers.
# Sourced by gates.sh; do not invoke directly.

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

# ---------------------------------------------------------------------------
# Gate 4 — wrapper-present (required)
# [Rule: Wrapper Survival Is the Load-Bearing Release Gate]
# [Domain: linuxserver-plex wrapper] head -c against the wrapper file at rest,
# not against ps -eo cmd, because the wrapper exec's into .orig at runtime.
# ---------------------------------------------------------------------------
gate_wrapper_present() {
    GATE_NAME="wrapper-present"
    GATE_TYPE="required"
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
