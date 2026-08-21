# plex-vaapi tests

This directory holds the bats-core suites that exercise
`custom-cont-init.d/50-vaapi-amdgpu.sh` directly, the contract tests against
the smoke-harness JSON output shape, the CLI behaviour tests for the
harness driver, and the runtime fixture the harness consumes for the
force-transcode gate.

The smoke harness itself lives at `scripts/test-vaapi.sh`. The init bats
suites are slower than the harness because each test starts and stops its
own container, so they run as a separate step (not from `make test`).

## Layout

| Path | Purpose | GPU required |
|------|---------|--------------|
| `init-idempotency.bats` | Wrap → restart → already-wrapped path. Asserts wrapper sha256 stable across `docker restart`, the idempotency-branch log lines appear on the second start, and the `.orig` siblings remain ELF. | yes |
| `init-prerequisites.bats` | Three skip branches in the init script: no `/dev/dri`, masked Mesa bundle, masked musl bundle. Asserts each skip log line and the absence of any wrap line. | no |
| `harness-cli.bats` | CLI behaviour of `scripts/test-vaapi.sh`: `--strict` interlock, unknown flag, `--help`, image-absent prereq abort. | no |
| `harness-json-shape.bats` | Contract tests against the harness's JSON output per `docs/test-harness-schema.md` — schema version, gate name set, status enum, type enum, required/advisory/prereq classification, summary invariants. Runs the harness once against a running container. | yes (and a running production container) |
| `fixtures/` | Generated MJPEG-in-MOV fixtures used by the smoke harness's transcode gate. Plex Transcoder ships without an h264 software decoder per `[Rule: Plex Transcoder Decoder Shape]`, so the fixture is mjpeg rather than h264; the encode side still exercises `h264_vaapi`. Gitignored — produced on demand by `scripts/generate-test-fixture.sh`. |

## Prerequisites

| Tool | Reason |
|------|--------|
| `docker` (host group access) | All suites manipulate containers. |
| `bats-core` | Suite runner. Install via your package manager. |
| `jq` | The harness contract tests use `jq` to walk the JSON output. |
| `bash` 5.0+ | The smoke harness uses the `EPOCHREALTIME` builtin (Bash 5+) for sub-millisecond per-gate timing. Bash 4 still runs the suite — elapsed timing degrades to zero rather than failing. |
| `/dev/dri/renderD128` | `init-idempotency.bats` and `harness-json-shape.bats` skip without it. `init-prerequisites.bats` and `harness-cli.bats` run anywhere. |

Container names carry a `-$$` PID suffix (`plex-vaapi-bats-idemp-12345`,
`plex-vaapi-bats-no-gpu-12345`, etc.) so concurrent bats invocations cannot
collide on the same host. Each test cleans up its own container in
teardown; a failed test that leaves a container behind disappears at
teardown rather than blocking the next invocation.

## Running locally

```bash
# Build the image first if you have not already
make build

# Run every suite
bats tests/

# Or a single suite
bats tests/harness-cli.bats
```

The CLI and init-prerequisite suites need no GPU and no running production
container, so contributor laptops without a GPU can still exercise them.
The idempotency and JSON-shape suites skip cleanly on GPU-absent hosts.

## CI orchestration

Phase 3 wires these suites into GitHub Actions across two runner classes:

| Suite | Runner | Job |
|-------|--------|-----|
| `init-prerequisites.bats`, `harness-cli.bats` | `ubuntu-latest` (GitHub-hosted) | `bats` |
| `harness-json-shape.bats` | `ubuntu-latest` (with built image and a brought-up container) | `harness-json-contract` |
| `init-idempotency.bats` | `self-hosted, linux, amd-gpu` (linux-lab-01) | `smoke-strict-gpu` |

The contract test runs on hosted runners because the prereq-absent skip
gates 5 and 7, so the harness still produces a JSON file the contract test
can validate without a real GPU. The idempotency suite needs GPU
passthrough end-to-end so the wrapper survives the restart and the
revalidation re-passes.
