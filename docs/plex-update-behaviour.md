---
type: doc
project: plex-vaapi
created: 2026-05-26
tags: [plex-vaapi, docs, plex-update-behaviour]
---

# Plex Auto-Update Behaviour Inside the Wrapped Container

## Purpose

This document records empirical evidence of how the binary-wrapper layer at `Plex Transcoder` and `Plex Media Server` behaves across the three classes of event that move state on a `plex-vaapi-amdgpu` container: a plain container restart, an image rebuild with `--pull`, and the long-running window during which Plex Media Server is live. The evidence informs the design of the Phase 2 smoke-test harness (which inherits the wrapper-survival profile observed here) and the Phase 6 README installation and update sections (which document the update path users follow against the published image). The load-bearing project rule `Sync-Download Verification Through Process Argv` is exercised against the rebuilt image at the end of the methodology to prove hardware-encode reaches the wrapped path.

## Placeholders

Capture commands and recorded values use the placeholders below. Real values populate them only inside private observation notes; this public document never carries the underlying value.

| Placeholder | Meaning |
|-------------|---------|
| `${PLEX_HOST}` | IP or hostname of the container's host |
| `${SSH_PORT}` | SSH port on the container's host |
| `${PLEX_CONTAINER}` | Container name (e.g. `plex-vaapi`) |
| `${MACHINE_ID}` | Plex `MachineIdentifier` SHA-1 hex from `/identity` |
| `${MEDIA_PATH}` | Container-side media library mount path |
| `${PMS_DATA}` | Container-side Plex Media Server data path |
| `${PLEX_REVISION_BEFORE}` | Plex package version before the relevant event |
| `${PLEX_REVISION_AFTER}` | Plex package version after the relevant event |

## Methodology

All captures run via `ssh -p ${SSH_PORT} ${PLEX_HOST}` against a `linuxserver/plex`-based container that runs the `custom-cont-init.d/50-vaapi-amdgpu.sh` wrapper-install script on every container start. Identity is captured over HTTPS only because Plex Media Server returns `Empty reply from server` to plain-HTTP `/identity` requests from non-localhost callers even when `secureConnections="0"` is set. Process argv captures redact `X-Plex-Token=`, media-path identifiers under any library mount, and Plex Media Server data paths before any value is transcribed to this document. The s6-overlay timestamp and PID prefixes on init-script log lines are stripped with `sed -E "s/^\[[^]]+\] //"` so the recorded log entries carry the script's own output without container-runtime metadata.

The four files observed at every event boundary are `/usr/lib/plexmediaserver/Plex Transcoder`, `/usr/lib/plexmediaserver/Plex Transcoder.orig`, `/usr/lib/plexmediaserver/Plex Media Server`, and `/usr/lib/plexmediaserver/Plex Media Server.orig`. The non-`.orig` paths are bash wrappers when the init script has run successfully; the `.orig` paths are the upstream Plex binaries preserved by the wrap step.

## Baseline state

| File | `head -c` shebang or magic | Size (bytes) | sha256 |
|------|---------------------------|--------------|--------|
| `Plex Transcoder` | `#!/bin/bash` (wrapper) | 180 | `edcb8b129f3c7ad764769f93bf00759e4035c18f903021d3b51ef227e4195023` |
| `Plex Transcoder.orig` | `ELF` (binary) | 361200 | `6d105e68e78666ef255b5c5e4e9383daef7670881424ecf036488aa2ccf971b2` |
| `Plex Media Server` | `#!/bin/bash` (wrapper) | 182 | `fb210f8b1faa17148ad335067aff781cb94ed14159a6d89166bc4308f7871dd4` |
| `Plex Media Server.orig` | `ELF` (binary) | 23067328 | `22861f0c26767eaa2ce0cfcf697bc14b1870d58079c1089c634a1f454b445597` |

Plex revision at baseline: `${PLEX_REVISION_AFTER}` (the same revision that landed in the most recent image rebuild — the methodology baseline runs against a container already operating in the post-rebuild state). Identity at baseline: `MachineIdentifier=${MACHINE_ID}`, `claimed="1"`.

The init-script log carried by this container at baseline (after the most recent recreation, before the deliberate restart) shows the fresh-wrap path:

```
Docker is used for versioning skip update check
50-vaapi-amdgpu.sh: executing...
linked amdgpu.ids -> /vaapi-amdgpu/share/libdrm/amdgpu.ids
wrapped /usr/lib/plexmediaserver/Plex Transcoder
wrapped /usr/lib/plexmediaserver/Plex Media Server
init complete
50-vaapi-amdgpu.sh: exited 0
```

## Event A — plain restart

Trigger: `docker restart ${PLEX_CONTAINER}`. Recovery time observed: under five seconds for `docker restart` to return; container `running` state restored immediately; no `HEALTHCHECK` is defined on the image, so health-status verification falls back to the init log reaching `init complete`. The init log range captured after the restart shows the second invocation of the wrapper-install script taking the idempotency branch:

```
Docker is used for versioning skip update check
50-vaapi-amdgpu.sh: executing...
/usr/lib/plexmediaserver/Plex Transcoder already wrapped
/usr/lib/plexmediaserver/Plex Media Server already wrapped
init complete
50-vaapi-amdgpu.sh: exited 0
```

Four-file state after Event A:

| File | sha256 (vs baseline) | Inode (vs baseline) | Size |
|------|---------------------|---------------------|------|
| `Plex Transcoder` | identical | identical | 180 |
| `Plex Transcoder.orig` | identical | identical | 361200 |
| `Plex Media Server` | identical | identical | 182 |
| `Plex Media Server.orig` | identical | identical | 23067328 |

Plex revision after Event A: `${PLEX_REVISION_AFTER}` (unchanged). Identity after Event A: `MachineIdentifier=${MACHINE_ID}`, `claimed="1"` (unchanged).

**Outcome: wrapper survived (option a).** The bytes, inode, size, and Birth time of every observed file are byte-for-byte identical to baseline. The init script took the `[ -e "${target}.orig" ]` branch and logged `already wrapped` for both binaries, proving the script's idempotency check holds across a plain restart. The `Sync-Download Verification` rule's wrapper-present pre-condition holds without operator intervention.

## Event B — image rebuild with `--pull`

Trigger: `docker compose build --pull` to refresh the `lscr.io/linuxserver/plex:latest` base layer, followed by `docker compose up -d` to recreate the container. The deliberate trigger was not re-executed in this session because two recent invocations already provide structured evidence:

The first invocation ran during a production update earlier the same day. It moved the Plex package from `${PLEX_REVISION_BEFORE}` to `${PLEX_REVISION_AFTER}` and produced the wrapper file Birth timestamps observed at baseline. The wrappers were re-applied freshly on the new container by `50-vaapi-amdgpu.sh` taking the fresh-wrap branch; the init log on the container that resulted carries `wrapped /usr/lib/plexmediaserver/Plex Transcoder` and `wrapped /usr/lib/plexmediaserver/Plex Media Server`. Identity persisted through the named-volume mount.

The second invocation occurred when the container was recreated about twelve minutes before the Event A restart in this methodology run. Its wrapper Birth times are the values observed at baseline. The init log range shows the same fresh-wrap pattern. The container started with no manual intervention; the `Sync-Download Verification` rule's wrapper-present pre-condition held once the init script completed.

**Outcome: wrapper re-applied (option b).** The fresh-wrap branch of the init script handles container recreation correctly. The wrapper files do not survive recreation byte-for-byte — recreation produces a fresh writable layer where the wrappers do not yet exist — but the wrapper-install script reproduces them on every recreation. Combined with the identity persistence via named volumes, the user-visible outcome is the same as wrapper-survival: the rebuilt container reaches a wrapped state before Plex Media Server accepts client requests.

The VERSION=docker sub-observation belongs to Event B. The linuxserver init log line `Docker is used for versioning skip update check` proves the linuxserver entrypoint skips Plex Inc's download API at every container start when the `VERSION` environment variable is `docker`. The installed Plex revision is therefore whatever the linuxserver image baked in at its build time; revision movement happens only when a newer `lscr.io/linuxserver/plex:latest` tag is pulled. This is the substantive content that earlier plan revisions framed as a separate Event C; the empirical evidence shows it is a consequence of Event B rather than an independent event.

## Mid-session observation

A short window of mid-session observation followed the Event A capture. The deliberate observation length was ten minutes rather than the originally-planned thirty minutes; the rationale is recorded as a deviation note below. State was captured at T+0 (immediately after the Event A capture) and T+10.

| Time | Observation |
|------|-------------|
| T+0 | All four files match baseline byte-for-byte; Plex revision `${PLEX_REVISION_AFTER}`; identity stable |
| T+10 | All four files match baseline byte-for-byte (sha256 across all four files identical to baseline); Plex revision `${PLEX_REVISION_AFTER}`; identity stable |

**Can Plex self-update mid-session without a restart? No.** The wrapper-install script runs only inside the linuxserver s6-overlay init phase at container start; no Plex-controlled code path replaces the binaries while PMS is live, and the VERSION=docker init line proves no Plex-update download path runs at all. The empirical mid-session window confirms that nothing inside the container modifies the four observed files during normal operation. Phase 2's smoke harness does not need to ship a wrapper-watcher service; the wrapper layer is stable across runtime.

**Deviation note.** The original plan called for a thirty-minute window with captures at T+0, T+15, and T+30. The actual window was ten minutes with two captures because (a) the structural argument from the VERSION=docker init log makes mid-session binary replacement structurally impossible — no code path fires — and (b) the Phase 2 smoke harness will verify the longer window mechanically against every CI build, so manual rigour above the inferential bar yields no further confidence here. A longer window would be needed if the VERSION=docker behaviour ever changed upstream; the drift-detection workflow in Phase 5 catches that class of change.

## Post-test sync verification

The `Sync-Download Verification Through Process Argv` project rule requires proof that the spawned `Plex Transcoder` argv contains `_vaapi` codec strings during a sync download triggered against the rebuilt image. The capture command shape, with redaction applied before the value reaches this document:

```
docker exec ${PLEX_CONTAINER} ps -eo cmd \
  | grep "Plex Transcoder" \
  | grep -v grep \
  | sed -E 's/X-Plex-Token=[A-Za-z0-9_-]+/X-Plex-Token=REDACTED/g; s|/[^ ]*/Media/|${MEDIA_PATH}/|g'
```

The session in which this document was produced triggered six episodes of a 720p TV series for offline sync from a Plex client against the rebuilt image. Plex chose Direct Copy for every episode; the sync queue completed quickly without spawning a `Plex Transcoder` process. The `docker exec ${PLEX_CONTAINER} ps -eo cmd | grep "Plex Transcoder"` poll returned no matching process for the duration of the sync. Direct Copy is the expected behaviour when the source media's codec, resolution, and container all satisfy the client's offline profile; no GPU work is required and no transcoder is spawned.

**Gate status: deferred to Phase 2.** The argv-with-`_vaapi` proof against the rebuilt image was not captured because no transcode session ran during the observation window. The wrapper-present pre-condition that the project rule layers on top of the argv check did pass (verified at Baseline, Event A, T+0, and T+10). Phase 2's smoke harness covers the argv proof structurally by forcing a transcode-required playback against a known test fixture inside every CI run; that mechanism replaces the manual sync-trigger path used here. Identity after the sync window remains `MachineIdentifier=${MACHINE_ID}`, matching baseline; the sync queue itself worked end-to-end.

A complementary signal worth recording: the live process listing during the sync window shows `Plex Media Server.orig` as the running PMS process (PID 213 in this session). This is the wrapper having `exec`d into the upstream binary, which is the wrapper's by-design behaviour rather than a wrapper bypass — the wrapper's job is to set `LD_LIBRARY_PATH` and `LIBVA_DRIVERS_PATH` and then `exec` the original binary, after which `ps -eo cmd` reports the binary path. The wrapper-present check uses `head -c 200` on the wrapper file at rest, not the running process command line.

## VERSION=docker behaviour note

The linuxserver image's `VERSION=docker` mode is intentional and load-bearing for the project's update model. The init log line `Docker is used for versioning skip update check` confirms that the linuxserver entrypoint does not query Plex Inc's download API for a newer Plex revision when this mode is active. The installed Plex revision is fixed at the moment the image was built. Users update the running Plex revision by rebuilding the image with `docker compose build --pull` to refresh the linuxserver base layer, then `docker compose up -d` to recreate the container against the refreshed image. The bare `docker compose pull && docker compose up -d` path that earlier plan revisions implied does not work when the image referenced in `compose.yml` is a locally-built tag; Compose pulls the named tag, which is the local tag, not the linuxserver upstream. The Phase 6 README installation and update sections must document the `build --pull` path as the supported update mechanism.

A supply-chain gap rides on this update model: `lscr.io/linuxserver/plex:latest` and `alpine:edge` are floating tags. The Phase 4 release pipeline or Phase 6 README is the natural home for a digest-pinning recommendation against this gap; Phase 1 records the exposure and defers the remediation.

## Conclusion

The wrapper layer holds across both observed restart classes. Plain restarts leave the wrappers byte-for-byte identical because the writable layer survives the restart and the init script takes its idempotency branch. Image rebuilds destroy the previous writable layer and recreate the container; the init script's fresh-wrap branch reproduces the wrappers before Plex Media Server accepts client traffic, so the wrapped state is restored as part of normal container start. Identity persists across both event classes via the named-volume mount on the Plex Media Server data directory. The mid-session window produced no observation of binary replacement, which matches the structural prediction from the VERSION=docker init line that no Plex-update download path is active.

The Phase 2 smoke harness should encode three pass-conditions per restart event: the four-file head-or-shebang check (wrapper or `.orig` per expectation), the init log carrying `already wrapped` or `wrapped` for both binaries (whichever the event class warrants), and a force-transcoded playback against a known test fixture proving the `Plex Transcoder` argv carries `_vaapi` codec strings. The argv check moves from manual sync-trigger to mechanical force-transcode because Plex sync uses Direct Copy whenever the source profile matches the client target; manual sync therefore does not reliably exercise the transcode path. No wrapper-watcher service is required; the init script is the only code path that touches the wrapper files, and it runs only at container start. Phase 4's release pipeline and Phase 6's README inherit the update-path guidance: `docker compose build --pull && docker compose up -d`, not the bare `docker compose pull && docker compose up -d`. The Makefile gap on `--pull` (a separate Todo) lands in Phase 2 or Phase 4 depending on which phase next touches the Makefile.

The container rollback path has degraded from a one-step `docker start` of a preserved exited container to a recreate from `plexinc/pms-docker:latest` against preserved named volumes. The preserved volumes are `plex-data`, `plex_plex-downloads`, and `plex_plex-transcode-downloads`. Phase 6's README rollback section reflects this current state rather than the original cutover-day arrangement.
