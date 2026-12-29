# Each secret can be read only by the pod that uses it, and the owner.
resource "google_secret_manager_secret_iam_member" "readers" {
  for_each = {
    github-oauth-client-secret = "ns/app/sa/app"
    github-webhook-secret      = "ns/app/sa/app"
    session-signing-key        = "ns/app/sa/app"
    turnstile-secret           = "ns/app/sa/app"
    worker-secret              = "ns/app/sa/app"
    gemini-api-key             = "ns/runs/sa/runner"
    tunnel-token               = "ns/edge/sa/cloudflared"
  }
  secret_id  = each.key
  role       = "roles/secretmanager.secretAccessor"
  member     = "${local.identity}/${each.value}"
  depends_on = [google_container_cluster.main]
}

# The app can sign with the GitHub App's key but never read it.
resource "google_kms_crypto_key_iam_member" "app" {
  crypto_key_id = local.data.signing_key
  role          = "roles/cloudkms.signer"
  member        = "${local.identity}/ns/app/sa/app"
  depends_on    = [google_container_cluster.main]
}

resource "google_project_iam_custom_role" "controller" {
  role_id = "pumphouseController"
  title   = "Pumphouse cluster controller"
  permissions = [
    "artifactregistry.packages.list",
    "artifactregistry.packages.delete",
    "artifactregistry.repositories.create",
    "artifactregistry.repositories.delete",
    "artifactregistry.repositories.get",
    "artifactregistry.repositories.getIamPolicy",
    "artifactregistry.repositories.setIamPolicy",
    "artifactregistry.tags.delete",
    "artifactregistry.tags.list",
    "artifactregistry.versions.delete",
    "artifactregistry.versions.list",
  ]
}

resource "google_project_iam_member" "controller" {
  project = local.project
  role    = google_project_iam_custom_role.controller.id
  member  = "${local.identity}/ns/controller/sa/controller"
  condition {
    title      = "not-pumphouse-images"
    expression = "!resource.matchTag('${local.data.platform_tag.key}', '${local.data.platform_tag.value}')"
  }
  depends_on = [google_container_cluster.main]
}
