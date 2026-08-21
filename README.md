# plex-vaapi

[![build-and-validate](https://github.com/pearsonc/plex-vaapi/actions/workflows/build-and-validate.yml/badge.svg)](https://github.com/pearsonc/plex-vaapi/actions/workflows/build-and-validate.yml)

A drop-in Plex Docker image that unlocks full hardware-accelerated transcoding on AMD GPUs under Linux — for streaming and sync downloads — and self-maintains by always running the latest Plex.

## What this fixes

If you run Plex Media Server in Docker on a Linux host with an AMD GPU — especially modern RDNA3 hardware like the Radeon 780M, RX 7000 series, or recent Ryzen APUs — hardware transcoding does not work out of the box. Plex's official Docker images ship an old musl libc and an old Mesa stack, neither of which supports current AMD GPUs. The visible failure is silent CPU fallback: streams transcode on the CPU, sync downloads to a tablet take forever and spin the fans, and the GPU sits idle. Existing community forks fix parts of this but break Plex's healthcheck or address decode only, not encode.

This project gives you a custom Plex Docker image, ready to pull from a public registry, that turns hardware transcoding on for AMD GPU users. Both hardware decode and hardware encode work, for live streaming and for sync downloads alike. Plex itself stays current automatically — every container start fetches the latest Plex Media Server revision, so you do not chase Plex updates by hand.

## Hardware support

| Tier | Generations | Status |
|------|-------------|--------|
| Verified | RDNA3 (Radeon 780M, RX 7000 series, recent Ryzen APUs) | Working in production |
| Best-effort, community-verified | RDNA 4 (RX 9000 series) | Expected to work via Mesa Edge; requires host kernel 6.10+ (6.12+ ideal) |
| Best-effort, community-verified | RDNA 2, Vega, and adjacent generations | Expected to work via Mesa Edge; reports welcome |

## Status

This repository is in active development. A comprehensive README with installation, configuration, deployment, rollback, and troubleshooting guides lands as part of the v1.0 release. Until then the deployment surface is unstable — pin to a specific image tag if you choose to use it now and expect breaking changes.

## How it works (short technical summary)

The image bundles a current Mesa, musl, libva, and libdrm stack extracted from Alpine Edge alongside the `linuxserver/plex` base image, and uses idempotent binary wrappers — not s6 environment variables, the technique that broke earlier forks — to scope `LD_LIBRARY_PATH` and `LIBVA_DRIVERS_PATH` to the Plex Media Server process tree only. Wrapping at the binary level leaves Plex's healthcheck and the rest of the container environment untouched, which is why this approach works where prior approaches failed. ldd-driven transitive dependency discovery captures the full library closure automatically, so Mesa updates that introduce new dependencies are absorbed without manual intervention.

## Testing

A smoke-test harness exercises the wrapper layer end-to-end against a built
image. The harness emits a JSON report under `logs/` and exits non-zero on
any required-gate failure. Default mode skips GPU-bound gates when
`/dev/dri/renderD128` is unavailable; strict mode is the CI/self-hosted GPU
runner entry point.

```bash
make build           # build the image (always --pull base)
make test            # smoke harness — default mode, skips allowed
make test-strict     # smoke harness — strict mode (CI/self-hosted GPU runner)
make lint            # hadolint + shellcheck across Dockerfile and scripts
bats tests/          # init-script idempotency and prerequisite suites
```

Configuration values like `CONTAINER`, `FIXTURE_PATH`, `TZ`, `PUID`, `PGID`,
and the media bind-mount come from a local `.env` (gitignored). Copy
`.env.example`, set the values that apply to your host, and the Makefile
plus `docker-compose.yml` pick them up automatically.

The strict mode runs an additional `docker restart` against the target
container to verify idempotency. Do not run `make test-strict` against a
long-running production container without a maintenance window.

See `tests/README.md` for the bats-core suite layout and CI orchestration
notes, and `docs/release-runbook.md` for the maintainer-side branch
protection and self-hosted runner registration walkthrough.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE) for the full text. The published Docker image is GPL-3.0 because it incorporates the `linuxserver/plex` GPL-3.0 base image.
