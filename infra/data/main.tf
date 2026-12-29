variable "installation" {
  description = "The path of installation.yaml."
  type        = string
}

variable "state_bucket" {
  description = "The bucket that holds the state of every stack."
  type        = string
}

variable "billing_account" {
  description = "The billing account that the Google Cloud project uses."
  type        = string
}

locals {
  installation = yamldecode(file(var.installation))
  project      = local.installation.google_project
  region       = local.installation.region
  workflow     = "${local.installation.organization}/pumphouse/.github/workflows/project-ci.yml"
}

data "google_project" "this" {}

data "terraform_remote_state" "edge" {
  backend = "gcs"
  config  = { bucket = var.state_bucket, prefix = "edge" }
}

## The app's database

resource "google_compute_disk" "database" {
  name = "pumphouse-database"
  type = "pd-balanced"
  zone = local.installation.zone
  size = 10

  # There is no other copy of the database.
  lifecycle { prevent_destroy = true }
}

## Pumphouse's own images

resource "google_artifact_registry_repository" "images" {
  repository_id = "pumphouse"
  location      = local.region
  format        = "DOCKER"
}

# The controller manages every image repository except those with this tag.
resource "google_tags_tag_key" "kind" {
  parent     = "projects/${local.project}"
  short_name = "pumphouse-kind"
}

resource "google_tags_tag_value" "platform" {
  parent     = google_tags_tag_key.kind.id
  short_name = "platform"
}

resource "google_tags_location_tag_binding" "images" {
  parent    = "//artifactregistry.googleapis.com/projects/${local.project}/locations/${local.region}/repositories/${google_artifact_registry_repository.images.repository_id}"
  tag_value = google_tags_tag_value.platform.id
  location  = local.region
}

resource "google_service_account" "build" {
  account_id   = "pumphouse-build"
  display_name = "Builds Pumphouse's own images"
}

resource "google_artifact_registry_repository_iam_member" "build" {
  repository = google_artifact_registry_repository.images.name
  location   = local.region
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.build.member
}

resource "google_storage_bucket" "build" {
  name                        = "${local.project}-pumphouse-build"
  location                    = local.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true
  lifecycle_rule {
    condition { age = 7 }
    action { type = "Delete" }
  }
}

# Cloud Build refuses a log bucket unless its account can also read the bucket's own settings.
resource "google_storage_bucket_iam_member" "build" {
  bucket = google_storage_bucket.build.name
  role   = "roles/storage.admin"
  member = google_service_account.build.member
}

## Secrets

locals {
  generated_secrets = {
    session-signing-key = random_password.session_signing_key.result
    tunnel-token        = data.terraform_remote_state.edge.outputs.tunnel_token
    turnstile-secret    = data.terraform_remote_state.edge.outputs.turnstile_secret
    worker-secret       = data.terraform_remote_state.edge.outputs.worker_secret
  }
  # `make up` sends the owner's own secrets straight to Secret Manager, so they are never in this state.
  owner_secrets = ["gemini-api-key", "github-oauth-client-secret", "github-webhook-secret"]
}

resource "random_password" "session_signing_key" {
  length  = 64
  special = false
}

resource "google_secret_manager_secret" "all" {
  for_each  = toset(concat(keys(local.generated_secrets), local.owner_secrets))
  secret_id = each.value
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "generated" {
  for_each    = toset(keys(local.generated_secrets))
  secret      = google_secret_manager_secret.all[each.value].id
  secret_data = local.generated_secrets[each.value]
}

## The GitHub App's signing key

resource "google_kms_key_ring" "github" {
  name     = "pumphouse"
  location = local.region
}

# `make up` imports the owner's key, because Terraform would put it in this state.
resource "google_kms_crypto_key" "github_app" {
  name                          = "github-app"
  key_ring                      = google_kms_key_ring.github.id
  purpose                       = "ASYMMETRIC_SIGN"
  import_only                   = true
  skip_initial_version_creation = true
  version_template {
    algorithm        = "RSA_SIGN_PKCS1_2048_SHA256"
    protection_level = "SOFTWARE"
  }
}

## How CI signs in to publish images

resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "pumphouse-ci"
  display_name              = "Project CI"
}

# Only the shared workflow at the accepted version can sign in, and only for a push. The branch
# decides whether a repo can publish previews or releases.
resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  attribute_mapping = {
    "google.subject"    = "'repo:' + assertion.repository_id"
    "attribute.preview" = "assertion.ref.startsWith('refs/heads/changes/') ? assertion.repository_id : 'none'"
    "attribute.release" = "assertion.ref == 'refs/heads/main' ? assertion.repository_id : 'none'"
  }
  attribute_condition = join(" && ", [
    "assertion.job_workflow_ref == '${local.workflow}@${local.installation.accepted_workflow}'",
    "assertion.repository_owner_id == '${local.installation.github.organization_id}'",
    "assertion.event_name == 'push'",
  ])
  oidc {
    issuer_uri        = "https://token.actions.githubusercontent.com"
    allowed_audiences = ["pumphouse-images"]
  }
}

## A second warning about spending

resource "google_billing_budget" "monthly" {
  billing_account = var.billing_account
  display_name    = "Pumphouse"
  budget_filter {
    projects = ["projects/${data.google_project.this.number}"]
  }
  amount {
    specified_amount { units = tostring(local.installation.budget_alert) }
  }
  dynamic "threshold_rules" {
    for_each = [0.5, 0.9, 1.0]
    content { threshold_percent = threshold_rules.value }
  }
}

output "image_repository" {
  value = "${local.region}-docker.pkg.dev/${local.project}/${google_artifact_registry_repository.images.name}"
}

output "build_account" {
  value = google_service_account.build.name
}

output "build_bucket" {
  value = google_storage_bucket.build.name
}

output "database_disk" {
  value = google_compute_disk.database.id
}

output "signing_key" {
  value = google_kms_crypto_key.github_app.id
}

output "key_ring" {
  value = google_kms_key_ring.github.id
}

output "platform_tag" {
  value = { key = google_tags_tag_key.kind.namespaced_name, value = google_tags_tag_value.platform.short_name }
}

output "ci_pool" {
  value = google_iam_workload_identity_pool.github.name
}

output "ci_provider" {
  value = google_iam_workload_identity_pool_provider.github.name
}
