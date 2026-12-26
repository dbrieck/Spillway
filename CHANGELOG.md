# Changelog

Releases are tagged `vMAJOR.MINOR.PATCH`. Pin the commit SHA, not the tag ([upgrading](docs/upgrading.md)).

## v0.3.1 (2026-12-26)

Image only. Terraform and the scaler are unchanged, so `terraform plan` shows no changes and the scaler
needs no redeploy. Run your image workflow once after bumping the pins.

- Image: Packer now waits 20 minutes, not the plugin default of 5, for the finished image to register
  (new Packer variable `state_timeout`). With a 60 GB disk full of toolchain and caches the image can
  take longer than 5 minutes to register. The build then failed with "time out while waiting for image
  to register" although the image went READY in the family a little later, so the smoke test and the
  prune of old images never ran and the build disk was left behind (`packer-*`, to delete by hand).

## v0.3.0 (2026-12-16)

Security: only the repositories and refs you choose may build the runner image.

- Security: new variable `image_build_repositories` decides which repositories may impersonate the
  image builder, apart from `github_repositories`, which decides whose jobs run on the pool. Before,
  every pool repository could build the image every runner boots, so admitting a repository to the
  pool trusted it with every other repository's jobs. Unset (`null`), it is `github_repositories`, as
  before. The workload identity provider's condition is the union of both lists, so pool repositories
  still get tokens for identities bound outside the module. See
  [upgrading](docs/upgrading.md#separating-image-builders-from-pool-repositories-image_build_repositories).

- Security: only `image_build_refs` (default `["refs/heads/main"]`) may impersonate the image builder
  through workload identity federation. Before, any ref of an allowed repository could, so a pushed
  feature branch could publish the image every later runner boots. `[]` keeps the old behaviour. See
  [upgrading](docs/upgrading.md#upgrading-to-v030-image-builds-from-the-default-branch-only).
- Scaler: the janitor no longer deletes the runner registration of a launch that is still inserting
  its VM. The scaler registers the JIT runner before it creates the VM, and a launch that walks
  stocked-out zones can take minutes; a janitor pass in between saw an offline runner with no VM and
  removed it, so the VM booted with a dead JIT config, idled out, and the job waited out the 10-minute
  boot grace for a relaunch. Runner and VM names now carry the registration time
  (`<prefix><jobId>-t<base36 seconds>-<suffix>`), and a registration with no VM is kept for 16 minutes.
- Image: `base.sh` checks the actions/runner tarball against its SHA-256 before installing it.
  `build-image.yml` takes the checksum from the release (the asset's digest, or the `BEGIN SHA
  linux-x64` marker in the release notes) and fails if it finds none; a manual `packer build` passes
  `-var runner_sha256=...` or gets a warning.
- Image: `build-image.yml` smoke-tests each new image (input `smoke_test`, default true). It boots one
  VM with `runner-smoke-test=TRUE`; `image/startup.sh` then checks that the runner user can run
  actions/runner, logs `ci-runner: smoke ok` or `smoke failed`, and powers off. On failure the workflow
  deprecates the new image, so the family resolves to the previous one, and fails. The image builder's
  role gains `compute.images.deprecate`.
- CI: `terraform test` (mocked provider) and actionlint run in the infra workflow.
- Docs: what a job on a runner can reach, in the README's security section.

Upgrade notes: Terraform, scaler and image changes. Bump all three pins, read the plan
([what it shows](docs/upgrading.md#what-the-v022-to-v030-plan-shows)), apply, deploy the scaler from
the release, then run the image workflow once. Image builds now need the default branch: set
`image_build_refs` first if yours isn't `main`.

## v0.2.2 (2026-11-23)

Commit `16c8f5115525f899c3087923efc1040306afebb2`.

- CIS GCP 1.5: the scaler and the image builder get custom roles (`spillwayScaler`,
  `spillwayImageBuilder`) instead of `compute.instanceAdmin.v1`, `compute.storageAdmin` and
  `compute.osAdminLogin`. Security Health Analytics reports ADMIN_SERVICE_ACCOUNT for any service
  account holding a role with "admin" in its name. The permission lists come from 30 days of audit logs
  (`authorizationInfo`) for both accounts plus the reads in the code.
- CIS GCP 3.8: VPC Flow Logs on the runner subnets. New variables `enable_flow_logs` (true),
  `flow_log_sampling` (0.1) and `flow_log_aggregation_interval` (`INTERVAL_5_MIN`), set low because flow
  logs bill by volume.
- CIS GCP 2.12: a Cloud DNS server policy with query logging on the runner network
  (`ci-runners-dns-logging`), and `dns.googleapis.com` in the enabled services. `enable_dns_logging`
  (true) turns it off if you manage the network's server policy yourself.
- `keep_legacy_admin_roles` (false): an upgrade aid that keeps the old predefined roles next to the
  custom ones for one apply.
- Docs: an [operations guide](docs/operations.md) (checking the pool, pausing and draining,
  troubleshooting, debugging a VM, canarying a scaler version), [upgrading](docs/upgrading.md), and this
  changelog. Upgrading covers adopting an existing install with `moved` or `import` blocks.
- `scripts/deploy-scaler.sh` refuses to build when `EXPECTED_COMMIT` is set and the checkout is at a
  different commit.
- Tuning: measured cost of two weeks on the tuned pool, where Cloud NAT data outweighs VM time, and
  how to measure your own pool without a billing export.
- `scripts/runner-speed.mjs` compares job run times on Spillway runners with your other self-hosted
  runners.
- Examples: `warm-nuget.sh` (NuGet cache warming), `pack-sources.sh` (a source snapshot that includes
  submodules) and `check-pins.sh` (a CI check that the image's toolchain matches the repository).

## v0.2.1 (2026-11-22)

Commit `4f03e460c28e3a2d5f03f3346474f335c30d6231`.

- Image: the workspace seed is extracted with root ownership, so git no longer refuses to fetch from it
  (`detected dubious ownership`) and the v0.2.0 image build passes. A failed seed now warns instead of
  failing the build.

Upgrade notes: move the image workflow pins to v0.2.1 and run an image build. No Terraform or scaler
changes.

## v0.2.0 (2026-11-22)

Commit `f561c81b0701b7cd7b58f2ede7b4427165d67b25`.

- Image: `build-image.yml` has two new inputs, both on by default. `seed_workspace` puts a depth-1
  clone of the built commit in the runner's job workspace, so `actions/checkout` fetches only what
  changed since the image. `action_archives` bakes the actions your workflows use into the runner's
  action archive cache.
- Scripts: `scripts/nat-bytes.mjs` reports NAT bytes per launched VM for a time window.
- Docs: a Cloud NAT section in `docs/tuning.md`; the setup example builds the image daily.

Upgrade notes: move the image workflow pins to v0.2.0 and run an image build. No Terraform or scaler
changes. Set `seed_workspace: false` and `action_archives: false` to keep the old behaviour.

## v0.1.1 (2026-11-19)

Commit `ea33603aafacdd6a9d200d22d36c40bff3b61a0e`.

- Terraform: the scaler's Cloud Run service no longer shows a `scaling` diff on every plan. The
  service-level block the API returns is now in `ignore_changes`; instance limits still come from
  `template.scaling`.
- Scaler: `engines` is `>=22`, so npm no longer warns on Node 24. The container still runs Node 22.
- Scaler: repository names are lowercase in task bodies and in the `reconcile decision`, `rerun decision`
  and related logs, whichever path queued the job.

Upgrade notes: no Terraform changes beyond the ignored block. Redeploy the scaler for the logging change.

## v0.1.0 (2026-11-17)

Commit `cb32ce301d027b6658dba11918772eb360c7fb1c`. First release: the scaler, the Terraform module, the
Packer image template and the reusable image workflow.
