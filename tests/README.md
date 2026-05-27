# plex-vaapi tests

This directory holds the bats-core suites that exercise
`custom-cont-init.d/50-vaapi-amdgpu.sh` directly, plus the runtime fixture
the smoke harness consumes for the force-transcode gate.

The smoke harness itself lives at `scripts/test-vaapi.sh`. The bats suites
are slower than the harness because each test starts and stops its own
container, so they run as a separate step (not from `make test`).

## Layout

| Path | Purpose |
|------|---------|
| `init-idempotency.bats` | Wrap → restart → already-wrapped path. Asserts wrapper sha256 stable across `docker restart`, the idempotency-branch log lines appear on the second start, and the `.orig` siblings remain ELF. |
| `init-prerequisites.bats` | Three skip branches in the init script: no `/dev/dri`, masked Mesa bundle, masked musl bundle. Asserts each skip log line and the absence of any wrap line. |
| `fixtures/` | Generated MJPEG-in-MOV fixtures used by the smoke harness's transcode gate. Plex Transcoder ships without an h264 software decoder, so the fixture is mjpeg rather than h264; the encode side still exercises `h264_vaapi`. Gitignored — produced on demand by `scripts/generate-test-fixture.sh`. |

## Prerequisites

| Tool | Reason |
|------|--------|
| `docker` (host group access) | All suites manipulate containers. |
| `bats-core` | Suite runner. Install via your package manager. |
| `/dev/dri/renderD128` | `init-idempotency.bats` skips without it. |

The bats suites use dedicated container names (`plex-vaapi-bats-idemp`,
`plex-vaapi-bats-no-gpu`, etc.) and `--rm` so they never touch a running
production `plex-vaapi` container. Each test cleans up its own container in
teardown; a failed test that leaves a container behind shows up as a
duplicate-name conflict on the next run, which is the intended early-warning.

## Running locally

```bash
# Build the image first if you have not already
make build

# Run the bats suites
bats tests/

# Or a single suite
bats tests/init-idempotency.bats
```

## CI orchestration

Phase 3 wires these suites into GitHub Actions as a separate job from
`make test`. The smoke harness runs on every push; the bats suites run on
the self-hosted GPU runner because the idempotency suite needs `/dev/dri`
passthrough.
