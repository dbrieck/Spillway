# Offline tests: every google resource is mocked, so `terraform test` needs no credentials and creates
# nothing. Run from terraform/: terraform init -backend=false && terraform test

mock_provider "google" {
  # Computed values the provider validates downstream (service_account_id must look like a real one).
  mock_resource "google_service_account" {
    defaults = {
      name  = "projects/test-project/serviceAccounts/mock-account@test-project.iam.gserviceaccount.com"
      email = "mock-account@test-project.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_iam_workload_identity_pool" {
    defaults = {
      name = "projects/123456/locations/global/workloadIdentityPools/github-ci"
    }
  }
}

variables {
  project_id          = "test-project"
  github_app_id       = "1"
  github_repositories = ["acme/app", "acme/infra"]
}

run "default_branch_only_by_default" {
  command = apply

  assert {
    condition     = toset(keys(google_service_account_iam_member.image_builder_wif)) == toset(["acme/app@refs/heads/main", "acme/infra@refs/heads/main"])
    error_message = "By default, only the default branch of each repository may impersonate the image builder."
  }

  assert {
    condition     = alltrue([for m in google_service_account_iam_member.image_builder_wif : strcontains(m.member, "/attribute.repository_ref/") && endswith(m.member, "@refs/heads/main")])
    error_message = "Image builder bindings must match repository and ref together."
  }

  assert {
    condition     = google_iam_workload_identity_pool_provider.github.attribute_mapping["attribute.repository_ref"] == "assertion.repository + '@' + assertion.ref"
    error_message = "The provider must map attribute.repository_ref."
  }
}

run "several_refs" {
  command = apply

  variables {
    github_repositories = ["acme/app"]
    image_build_refs    = ["refs/heads/main", "refs/tags/release"]
  }

  assert {
    condition     = toset(keys(google_service_account_iam_member.image_builder_wif)) == toset(["acme/app@refs/heads/main", "acme/app@refs/tags/release"])
    error_message = "Each repository and ref pair gets its own binding."
  }
}

run "empty_refs_allow_any_ref" {
  command = apply

  variables {
    image_build_refs = []
  }

  assert {
    condition     = toset(keys(google_service_account_iam_member.image_builder_wif)) == toset(["acme/app", "acme/infra"])
    error_message = "An empty image_build_refs keeps the repository-wide binding (and its state address)."
  }

  assert {
    condition     = alltrue([for m in google_service_account_iam_member.image_builder_wif : strcontains(m.member, "/attribute.repository/acme/")])
    error_message = "An empty image_build_refs binds the whole repository."
  }
}

run "rejects_short_refs" {
  command = plan

  variables {
    image_build_refs = ["main"]
  }

  expect_failures = [var.image_build_refs]
}

# image_build_repositories: who may build the image, apart from who may run jobs on the pool.

run "build_repositories_default_to_pool_repositories" {
  command = apply

  assert {
    condition     = local.image_build_repositories == var.github_repositories
    error_message = "With image_build_repositories unset, every pool repository may build the image."
  }

  assert {
    condition     = google_iam_workload_identity_pool_provider.github.attribute_condition == "assertion.repository in ['acme/app', 'acme/infra']"
    error_message = "With image_build_repositories unset, the provider condition is github_repositories, as before."
  }
}

run "build_repositories_narrow_the_image_builder" {
  command = apply

  variables {
    github_repositories      = ["acme/app", "acme/infra", "acme/side-project"]
    image_build_repositories = ["acme/app"]
  }

  assert {
    condition     = toset(keys(google_service_account_iam_member.image_builder_wif)) == toset(["acme/app@refs/heads/main"])
    error_message = "Only image_build_repositories may impersonate the image builder."
  }

  assert {
    condition     = google_iam_workload_identity_pool_provider.github.attribute_condition == "assertion.repository in ['acme/app', 'acme/infra', 'acme/side-project']"
    error_message = "A subset of github_repositories leaves the provider condition unchanged: pool repositories still get tokens."
  }

  assert {
    condition     = local.env["ALLOWED_REPOS"] == "acme/app,acme/infra,acme/side-project"
    error_message = "Pool admission (ALLOWED_REPOS) stays on github_repositories."
  }
}

run "build_repositories_outside_the_pool" {
  command = apply

  variables {
    github_repositories      = ["acme/app"]
    image_build_repositories = ["acme/infra"]
  }

  assert {
    condition     = toset(keys(google_service_account_iam_member.image_builder_wif)) == toset(["acme/infra@refs/heads/main"])
    error_message = "An image-only repository gets the image builder binding."
  }

  assert {
    condition     = google_iam_workload_identity_pool_provider.github.attribute_condition == "assertion.repository in ['acme/app', 'acme/infra']"
    error_message = "The provider condition is the union of both lists."
  }

  assert {
    condition     = local.env["ALLOWED_REPOS"] == "acme/app"
    error_message = "image_build_repositories never admits jobs to the pool."
  }
}

run "build_repositories_with_any_ref" {
  command = apply

  variables {
    github_repositories      = ["acme/app", "acme/infra"]
    image_build_repositories = ["acme/app"]
    image_build_refs         = []
  }

  assert {
    condition     = toset(keys(google_service_account_iam_member.image_builder_wif)) == toset(["acme/app"])
    error_message = "With any ref allowed, only image_build_repositories get the repository-wide binding."
  }
}

run "rejects_empty_build_repositories" {
  command = plan

  variables {
    image_build_repositories = []
  }

  expect_failures = [var.image_build_repositories]
}

run "rejects_malformed_build_repositories" {
  command = plan

  variables {
    image_build_repositories = ["app"]
  }

  expect_failures = [var.image_build_repositories]
}
