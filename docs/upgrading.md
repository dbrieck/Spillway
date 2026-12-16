# Upgrading

A Spillway release is used in three places, and all three should point at the same commit:

| Where | What to change |
|---|---|
| Your root module | `?ref=` in the module `source`: `git::https://github.com/dbrieck/spillway.git//terraform?ref=<sha>` |
| Your image workflow | `uses: dbrieck/spillway/.github/workflows/build-image.yml@<sha>` and its `spillway_ref: <sha>` input |
| The scaler deploy | The Spillway checkout you run `scripts/deploy-scaler.sh` from |

## Pin the commit, not the tag

Tags can be moved; commits can't. Pin the release's full commit SHA and keep the tag in a comment,
the same way you would pin a third-party action:

```hcl
# v0.2.1
source = "git::https://github.com/dbrieck/spillway.git//terraform?ref=4f03e460c28e3a2d5f03f3346474f335c30d6231"
```

Look the SHA up with `git ls-remote https://github.com/dbrieck/spillway.git refs/tags/<tag>`, and
check it against the [release page](https://github.com/dbrieck/spillway/releases). When you deploy the
scaler, pass the same SHA so the script refuses to build anything else:

```bash
git clone --branch <tag> https://github.com/dbrieck/spillway.git && cd spillway
EXPECTED_COMMIT=<sha> scripts/deploy-scaler.sh my-ci-project
```

## Steps

Bump all three pins in one pull request in your infrastructure repository, then:

1. Read [CHANGELOG.md](../CHANGELOG.md) for the release, especially anything under *Upgrade notes*.
2. `terraform init -upgrade`, then `terraform plan -out=plan.tfplan`. Read the plan. A release with no
   Terraform changes should show none; anything that replaces the network, the service accounts or the
   Cloud Run service deserves a second look.
3. `terraform apply plan.tfplan`.
4. Deploy the scaler from the pinned checkout. To try it on one VM first, follow the canary in
   [operations](operations.md#rolling-out-a-new-scaler-version).
5. If the release changed anything under `image/`, run your image workflow once instead of waiting for
   the next scheduled build.

## Upgrading to v0.3.0: image builds from the default branch only

Before v0.3.0, a workflow on any ref of a repository in `github_repositories` could impersonate the
image builder, including a feature branch someone pushed. v0.3.0 binds it to `image_build_refs`, by
default `["refs/heads/main"]`, and adds an `attribute.repository_ref` mapping to the workload identity
provider. The plan updates the provider in place and replaces each `image_builder_wif` binding with
one keyed by `<repository>@<ref>`.

- If your default branch is not `main`, or you build images from a tag, set `image_build_refs` first.
- Scheduled runs use the default branch. A `workflow_dispatch` from another branch now fails at
  `google-github-actions/auth` with a permission error on `iam.serviceAccounts.getAccessToken`.
- `image_build_refs = []` keeps the old repository-wide binding and its state addresses.

The same release adds `compute.images.deprecate` to the image builder's role, which the image
workflow's new smoke test uses to roll back an image that fails it. Apply before running the new
workflow; until then a failed smoke test still fails the job but cannot deprecate the image.

### What the v0.2.2 to v0.3.0 plan shows

With `image_build_refs` at its default:

- `google_iam_workload_identity_pool_provider.github`: updated in place (the `attribute.repository_ref`
  mapping). Its `attribute_condition` doesn't change unless `image_build_repositories` names a
  repository outside `github_repositories`.
- `google_project_iam_custom_role.image_builder`: updated in place (`compute.images.deprecate`).
- `google_service_account_iam_member.image_builder_wif`: every `["<repository>"]` binding destroyed, and
  one `["<repository>@refs/heads/main"]` created for each repository in `image_build_repositories`
  (default: `github_repositories`).

Nothing else: no network, NAT, Cloud Run or pool name changes. The scaler (janitor fix) is rolled by
deploying it from the release; Terraform ignores its image.

### Separating image builders from pool repositories (`image_build_repositories`)

Before v0.3.0, `github_repositories` also decided both which repositories' jobs run on
the pool and which repositories may impersonate the image builder. Leaving the new variable unset
keeps that.

To let fewer repositories build the image than run jobs, set it, for example to the repository that
calls `build-image.yml`:

```hcl
  github_repositories      = ["acme/app", "acme/website"]
  image_build_repositories = ["acme/app"]
```

The image builder then gets bindings only for the repositories you listed (combined with
`image_build_refs`, so `acme/app@refs/heads/main` above); the others lose theirs. The scaler's `ALLOWED_REPOS` and the workload identity
provider's condition still list every pool repository, so their jobs keep landing on the runners and
any identity you bound to them outside the module keeps working. A listed repository outside
`github_repositories` adds it to the provider's condition (an in-place update) but not to the pool.

Before you apply, check that no other repository calls `build-image.yml` for this pool: after the
apply its run fails at `google-github-actions/auth` with a permission error on
`iam.serviceAccounts.getAccessToken`.


## Upgrading to v0.2.2: custom roles

v0.2.2 replaces the predefined admin roles of the scaler (`compute.instanceAdmin.v1`) and the image
builder (`compute.instanceAdmin.v1`, `compute.storageAdmin`, `compute.osAdminLogin`) with custom roles.
Swapping them in one apply is safe for IAM itself (a removed binding and an added one take effect
within a minute or two of each other), but a permission missing from a custom role would only show
when a VM launch or an image build fails. To keep the old roles until you have seen both work:

1. Set `keep_legacy_admin_roles = true` on the module and apply. The plan adds the two custom roles
   and their bindings and leaves the old bindings alone.
2. Run the image workflow once and let a burst of jobs launch and delete runner VMs. Then look for
   denials:
   ```bash
   gcloud logging read 'protoPayload.status.code=7 AND protoPayload.authenticationInfo.principalEmail:("ci-scaler@" OR "ci-image-builder@")'      --project my-ci-project --freshness=1d
   ```
   While the old roles are still bound, a permission missing from a custom role is not denied, so
   also compare the permissions in the audit logs' `authorizationInfo` with the role definitions.
3. Remove `keep_legacy_admin_roles` and apply. The plan deletes only the old bindings.

Google reserves a deleted custom role's ID for several weeks, so a destroy followed by an apply in the
same project within that window fails on the role. Undelete it with
`gcloud iam roles undelete spillwayScaler --project my-ci-project` (likewise `spillwayImageBuilder`)
and import it.

The project may already have a Cloud DNS server policy on the runner network (one per network). If
so, `terraform import 'module.spillway.google_dns_policy.ci[0]' projects/my-ci-project/policies/<name>`
before applying, or set `enable_dns_logging = false`.

## Rolling back

Put the three pins back and apply. Roll the scaler back to its previous Cloud Run revision with
`gcloud run services update-traffic ci-scaler --to-revisions <revision>=100` rather than redeploying,
and deprecate a bad image so its family resolves to the previous one (see
[operations](operations.md#the-runner-image)).

## Adopting an existing install

If you already run your own version of this stack (a scaler, runner VMs, Terraform for them) and want
to move onto the module without a gap in CI, adopt the live resources instead of recreating them.

**Keep the pool's identity.** Set `pool_name` to the value of the label your VMs already carry under
`ci-runner`, and `runner_name_prefix` to the prefix your runners are already named with. The janitor
only touches VMs and runners that match both, so a different value would leave every live VM and runner
registration orphaned.

**Same Terraform state, resources at root addresses:** add a `moved` block per resource in your root
module, next to the module call. One block moves a resource with all its `for_each` instances:

```hcl
moved {
  from = google_cloud_run_v2_service.scaler
  to   = module.spillway.google_cloud_run_v2_service.scaler
}

moved {
  from = google_compute_subnetwork.ci
  to   = module.spillway.google_compute_subnetwork.ci
}
```

`terraform state list` shows your current addresses; the module's are the `resource` blocks under
`terraform/`. Your own resource names won't always match the module's, so map each one.

**Created by hand, or in another state:** use `import` blocks instead, one per instance. Import IDs are
in each resource's page of the Google provider docs:

```hcl
import {
  to = module.spillway.google_cloud_run_v2_service.scaler
  id = "projects/my-ci-project/locations/us-central1/services/ci-scaler"
}
```

The module's resource names are fixed (the service `ci-scaler`, the queue `ci-reconcile`, the network
`ci-runners`, the service accounts `ci-scaler`, `ci-runner-vm`, `ci-scaler-invoker` and
`ci-image-builder`, and so on). Anything of yours with a different name is created fresh next to the
old one, which is fine for most resources but not for the GitHub App's webhook URL: the scaler's URL
changes if the service is new, so update the app afterwards.

Then:

1. `terraform plan -out=plan.tfplan` and read it. It should list moves or imports and in-place updates,
   and no destroy of the network, the Cloud Run service, the queue or the secrets. A destroy there means
   a missing `moved` or `import` block or an address that doesn't match.
2. Apply the plan, then deploy the scaler from the pinned release.
3. Canary it as in [operations](operations.md#rolling-out-a-new-scaler-version) before restoring
   `max_runners`.
4. Once applied, the `moved` and `import` blocks can be deleted.
