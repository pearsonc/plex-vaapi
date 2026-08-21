# Release runbook

Maintainer-facing reference for the one-time admin tasks that gate the
`build-and-validate` workflow. None of these steps are executable from CI;
each requires repository admin access on GitHub and, for the self-hosted
runner step, shell access to the host that exposes the AMD GPU.

For the workflow itself see `.github/workflows/build-and-validate.yml`.
For the JSON contract downstream consumers depend on see
[`docs/test-harness-schema.md`](test-harness-schema.md).

## Branch protection

The five jobs in `build-and-validate` are configured as required status
checks on the protected branch through the GitHub UI; there is no
committed configuration for this — branch protection lives outside the
repo by GitHub's design. Walk the UI once when the workflow first goes
live, then again whenever the required check names change.

1. Open the repository settings:
   `https://github.com/<owner>/<repo>/settings/branches`.
2. Click **Add branch protection rule** (first time) or **Edit** on the
   existing `main` rule.
3. Set **Branch name pattern** to `main`.
4. Enable **Require a pull request before merging**. Sub-options:
   - **Require approvals** — at minimum one approving review.
   - **Dismiss stale pull request approvals when new commits are pushed**.
5. Enable **Require status checks to pass before merging**. Sub-options:
   - **Require branches to be up to date before merging**.
   - In the **Status checks** search box, add each check name exactly:
     - `lint`
     - `bats`
     - `harness-json-contract`
     - `smoke-strict-gpu`

   The workflow's `smoke-hosted` job is intentionally NOT a required check.
   Hosted Ubuntu runners lack `/dev/dri`, which means the init script's
   GPU-absent skip branch fires and several required gates fail by design
   on that runner. `smoke-hosted` exists as an informational signal that
   the image still builds, the container still starts, and the harness
   still emits a JSON report under those conditions; its gate-level
   results are not load-bearing. Add it to required checks only if the
   project later changes the init script to install the wrapper layer
   without a GPU.
6. Enable **Require approval for first-time contributors** under the
   workflow security section so a pull request from a brand-new fork
   cannot autorun on the self-hosted runner.
7. Save the rule.

Repeat the rule for `develop` if the project later adopts a two-tier
release flow; until then `develop` remains the merge target and the
protection above only applies on `main`.

The required-check names match the `name:` strings on each job inside
`.github/workflows/build-and-validate.yml` — keep them in sync. Renaming
a job is a breaking change for branch protection and must update this
runbook in the same commit.

## Self-hosted runner registration

The `smoke-strict-gpu` job runs on a self-hosted runner labelled
`self-hosted,linux,amd-gpu`. The runner host must expose `/dev/dri/renderD128`
and have Docker installed with the compose plugin. One runner per host is
sufficient; the workflow concurrency group cancels superseded runs.

1. **Generate a registration token**. Open
   `https://github.com/<owner>/<repo>/settings/actions/runners`, click
   **New self-hosted runner**, select **Linux** and **x64**. GitHub
   displays a one-time registration token that expires in one hour.
2. **Install the runner binary on the host**.
   ```bash
   sudo mkdir -p /opt/actions-runner
   sudo chown "$USER":"$USER" /opt/actions-runner
   cd /opt/actions-runner
   # Substitute the latest runner version from the GitHub release notes
   # at https://github.com/actions/runner/releases.
   RUNNER_VERSION="<latest>"
   curl -o actions-runner-linux-x64.tar.gz -L \
     "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz"
   tar xzf actions-runner-linux-x64.tar.gz
   ```
3. **Configure the runner** with the labels the workflow's `runs-on`
   line expects.
   ```bash
   ./config.sh \
     --url "https://github.com/<owner>/<repo>" \
     --token "<registration-token>" \
     --name "plex-vaapi-gpu-runner" \
     --labels "self-hosted,linux,amd-gpu" \
     --work "_work" \
     --unattended
   ```
   The registration token is consumed by this command and is not stored
   anywhere afterwards. Per `[Rule: No Secrets in Repo]` the token never
   enters a committed file.
4. **Install the systemd unit for autostart**. The runner ships a helper
   that writes a unit named `actions.runner.<owner>-<repo>.<name>.service`.
   ```bash
   sudo ./svc.sh install "$USER"
   sudo ./svc.sh start
   sudo ./svc.sh status
   ```
5. **Verify the runner is online**. Refresh
   `https://github.com/<owner>/<repo>/settings/actions/runners`; the
   runner should appear with a green Idle status and the three labels.

Trigger a `workflow_dispatch` of `build-and-validate` after the runner is
online to confirm the `smoke-strict-gpu` job is picked up. Run-log header
shows the runner name.

To remove the runner later, on the host:

```bash
cd /opt/actions-runner
sudo ./svc.sh stop
sudo ./svc.sh uninstall
./config.sh remove --token "<removal-token>"
```

The removal token is generated the same way as the registration token and
also expires in one hour.

## Plex Claim token rotation

The `smoke-strict-gpu` job's container is unclaimed by design — the
test fixture and gates run without an authenticated Plex account.
Production deployments running the published image do need a fresh Plex
Claim token at first start:

1. Fetch a fresh token from `https://www.plex.tv/claim`. The token lives
   for five minutes and is single-use.
2. Set `PLEX_CLAIM=<token>` in the production `.env` file (gitignored;
   never commit a token even temporarily per `[Rule: No Secrets in Repo]`).
3. Bring the container up with `docker compose up -d`. The token is
   consumed on first claim and ignored on every subsequent start.

If the production container is re-created or moved to a new host, repeat
the claim with a fresh token. A reclaim against a working container is a
no-op.

## When this runbook changes

Edit this runbook whenever any of the following change in the same
commit:

| Change | Why this runbook updates |
|--------|--------------------------|
| Job name added or renamed in `.github/workflows/build-and-validate.yml` | Branch protection required-check names must match |
| Self-hosted runner labels change | The `runs-on` line and the registration command must match |
| New required secret introduced in CI | Add to the runner setup or branch-protection sections as a rotation note |
| Self-hosted runner host migrates | Update the rotation note that points at the runner naming convention |

## Related

- [`docs/test-harness-schema.md`](test-harness-schema.md) — JSON contract
  that downstream consumers (the Phase 4 release pipeline, the Phase 5
  drift detector) depend on.
- `tests/README.md` — bats suite layout and what each suite covers.
- `README.md` — user-facing pitch and testing entry points.
