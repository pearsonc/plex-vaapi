# Test harness JSON schema

`scripts/test-vaapi.sh` emits a JSON report for every run. This document is the
contract downstream consumers — the GitHub Actions workflow, the contract test
under `tests/harness-json-shape.bats`, the Phase 4 release pipeline, and the
Phase 5 drift detector — depend on. The shape is stable within a major
`schema_version`; breaking changes bump the version and the contract test pins
to the bumped version.

## File location

The driver writes a timestamped file under `logs/` for every run and updates a
`logs/test-vaapi-latest.json` symlink alongside it. The default path is
`logs/test-vaapi-<UTC-timestamp>.json` (e.g. `logs/test-vaapi-20260527T180102Z.json`).
The `--output` flag overrides the path; the `OUTPUT` environment variable
overrides the default if `--output` is absent. The symlink target is the
basename of the most recent file, never an absolute path, so the `logs/`
directory remains portable across hosts.

## Versioning policy

`schema_version` is an integer starting at `1`. Additive changes (new top-level
fields, new per-gate fields, new summary keys, new enum members on `status` or
`type`) are NOT breaking and do not bump the version — consumers MUST ignore
unknown keys and tolerate new enum values they do not recognise. Breaking
changes — renamed or removed fields, semantic changes to existing fields,
removed enum members — DO bump the version. Every bump lands in this document
and in `tests/harness-json-shape.bats` together, in the same commit, so the
contract test refuses any report whose version does not match the document.

The current `schema_version` is **1**.

## Top-level shape

```jsonc
{
  "schema_version": 1,
  "run_started_at":   "2026-05-27T18:01:02Z",  // ISO 8601 UTC, Z-suffixed
  "run_completed_at": "2026-05-27T18:01:48Z",
  "container": "plex-vaapi",
  "image": "plex-vaapi-amdgpu:latest",
  "strict": false,
  "include_restart": false,
  "aborted_after": null,                       // string or null
  "gates":   [ /* see "Per-gate object" */ ],
  "summary": { /* see "Summary block"   */ }
}
```

| Field | Type | Notes |
|-------|------|-------|
| `schema_version` | integer | Always present; pinned per the versioning policy above. |
| `run_started_at` | string (ISO 8601 UTC) | Captured before the first gate fires. |
| `run_completed_at` | string (ISO 8601 UTC) | Captured after the last gate that ran. |
| `container` | string | The Docker container the driver targeted. |
| `image` | string | The image tag the driver expected the container to be using. |
| `strict` | boolean | True if `--strict` was passed. Promotes skips to fails. |
| `include_restart` | boolean | True if `--include-restart` was passed. Required when `strict` is true. |
| `aborted_after` | string or null | Non-null when a prereq gate failed and the driver short-circuited (`"image-present failed"` or `"container-running failed"`). The remaining gates are absent from `gates` in this case. |
| `gates` | array | Per-gate result objects, in execution order. |
| `summary` | object | Roll-up counters; see the summary section. |

## Per-gate object

Every entry in `gates` matches this shape:

```jsonc
{
  "gate":       "wrapper-present",
  "status":     "pass",          // pass | fail | skipped
  "type":       "required",      // required | advisory | prereq
  "detail":     "both wrappers in place; both .orig siblings are ELF",
  "elapsed_ms": 218
}
```

| Field | Type | Notes |
|-------|------|-------|
| `gate` | string | Stable identifier from the gate name set below. |
| `status` | string enum | One of `pass`, `fail`, `skipped`. |
| `type` | string enum | One of `required`, `advisory`, `prereq`. Drives the exit-code logic — see below. |
| `detail` | string | One-line human summary. Token-shaped values are redacted before they reach this field per `[Rule: No Secrets in Repo]`. |
| `elapsed_ms` | integer | Wall-clock milliseconds the gate took. Captured with Bash `EPOCHREALTIME` for sub-millisecond accuracy. |

## Gate name set

The set is closed in `schema_version: 1`. Adding or removing a gate is a
breaking change that bumps the version. Renaming a gate is also a breaking
change. Reordering gates within `gates` is NOT a breaking change because the
contract is the set, not the order — consumers SHOULD index by `gate` rather
than by array position.

| `gate` | `type` | Description |
|--------|--------|-------------|
| `image-present` | `prereq` | The expected image is built and present on the daemon. |
| `container-running` | `prereq` | The target container is up and the init script has logged `init complete`. |
| `init-log-clean` | `advisory` | The container's init log shows `init complete` and no `[ERROR]` lines since the most recent start. |
| `wrapper-present` | `required` | Both `Plex Transcoder` and `Plex Media Server` are wrappers; both `.orig` siblings are ELF binaries. |
| `vainfo-profiles` | `required` | Bundled `vainfo` (invoked through the musl loader) reports at least one VAProfile entry. |
| `transcoder-hwaccels` | `required` | `Plex Transcoder -hwaccels` lists `vaapi`. |
| `transcode-argv-vaapi` | `required` | A forced transcode spawned via direct `Plex Transcoder` invocation appears in `ps -eo cmd` carrying the `h264_vaapi` codec flag against the `.orig` sibling. |
| `identity-stable` | `advisory` | Two reads of `/identity` from inside the container return the same hashed MachineIdentifier. The raw identifier never leaves the gate function — only the SHA-256 prefix is compared. |
| `idempotency-restart` | `required` | A `docker restart` cycle preserves wrapper byte content, both binaries take the `already wrapped` branch on the second init, and `wrapper-present` plus `vainfo-profiles` plus `transcoder-hwaccels` plus `transcode-argv-vaapi` all re-pass. Gated by `--include-restart`; absent when the flag is off. |

### Type semantics

`prereq` — if a `prereq` gate fails, `aborted_after` is set and the remaining
gates are omitted from `gates`. The exit code is non-zero. Prereq failures
indicate the harness preconditions were not met on this host; later gates
would fail noisily for the same upstream reason.

`required` — every `required` gate contributes to the release-block decision.
A `required` gate that reports `fail` increments `summary.required_failed`
and forces the exit code to non-zero. A `required` gate that reports
`skipped` is tolerated in default mode (exit code unaffected) but promoted to
a fail under `--strict`.

`advisory` — advisory gates measure quality signals that should not block a
release. A `fail` increments `summary.advisory_failed` and shows in the
human-readable output, but the exit code remains zero unless a `required`
gate also failed.

## Summary block

```jsonc
{
  "total":            9,
  "passed":           8,
  "failed":           1,
  "skipped":          0,
  "required_failed":  0,
  "advisory_failed":  1
}
```

| Field | Type | Notes |
|-------|------|-------|
| `total` | integer | `gates.length`. |
| `passed` | integer | Count of gates with `status: "pass"`. |
| `failed` | integer | Count of gates with `status: "fail"`. |
| `skipped` | integer | Count of gates with `status: "skipped"`. |
| `required_failed` | integer | Count of gates with `type: "required"` AND `status: "fail"`. |
| `advisory_failed` | integer | Count of gates with `type: "advisory"` AND `status: "fail"`. |

Invariants:

- `passed + failed + skipped == total`
- `required_failed <= failed`
- `advisory_failed <= failed`

## Exit-code semantics

```
exit_code = 0   default
exit_code = 1   if required_failed > 0
exit_code = 1   if aborted_after != null (prereq failure short-circuited the run)
exit_code = 1   if strict and skipped > 0
exit_code = 64  on CLI usage error (unknown flag, --strict without --include-restart)
exit_code = 66  if the gate library is unreadable
exit_code = 69  if a required tool (docker, jq, awk, sed, grep) is missing
```

Advisory failures never block the exit code. A run with one advisory fail and
zero required fails exits zero by design — operators see the advisory failure
in the human-readable output and can choose to treat it as a quality signal
without blocking a release.

## Consumer guidance

GitHub Actions consumers (the `harness-json-contract` job, the Phase 4
release pipeline) SHOULD parse the JSON file rather than the human-readable
stdout. The human output exists for terminal use and is not part of this
contract.

When checking gate health, index by `gate` name rather than array position.
Reordering is non-breaking; renaming is breaking but bumps `schema_version`.

When checking summary health, prefer `required_failed > 0` as the
release-block predicate. Using `failed > 0` will treat advisory failures as
release blocks and produces false-positive blocks.

When a `prereq` gate fails, `gates` is shorter than the documented gate set.
Consumers MUST tolerate missing gate names in this case — the `aborted_after`
field carries the reason. Do not assume every gate is always present.

For new consumers, the minimal correctness check is:

```bash
jq -e '
  .schema_version == 1
  and (.summary.required_failed == 0)
  and (.aborted_after == null)
' logs/test-vaapi-latest.json
```

That predicate is true iff the run completed all prereqs, did not block on a
required gate, and emitted the expected schema.

## Related

- [[Claude/Rules/plex-vaapi/rules]] — project rules carrying the wrapper-survival, sync-download-verification, decoder-shape, and musl-loader rules cited above.
- [[Claude/Plans/plex-vaapi/2026-05-27-phase-3-ci-pipeline]] — the plan that locked this contract.
- `tests/harness-json-shape.bats` — the contract test that pins every assertion above.
- `.github/workflows/build-and-validate.yml` — the workflow's `harness-json-contract` job runs the contract test against a real harness run.
