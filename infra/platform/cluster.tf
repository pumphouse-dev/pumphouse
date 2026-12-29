resource "google_service_account" "nodes" {
  account_id   = "pumphouse-nodes"
  display_name = "The cluster's nodes"
}

# Nodes pull every image, so project pods hold no registry credentials.
resource "google_project_iam_member" "nodes" {
  for_each = toset(["roles/container.defaultNodeServiceAccount", "roles/artifactregistry.reader"])
  project  = local.project
  role     = each.value
  member   = google_service_account.nodes.member
}

resource "google_compute_network" "main" {
  name                    = "pumphouse"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "main" {
  name                     = "pumphouse"
  network                  = google_compute_network.main.id
  ip_cidr_range            = "10.0.0.0/20"
  private_ip_google_access = true
}

# Everything that has to outlive the cluster is in the data stack, so the cluster itself is not protected.
resource "google_container_cluster" "main" {
  name                = "pumphouse"
  location            = local.region
  enable_autopilot    = true
  deletion_protection = false
  network             = google_compute_network.main.id
  subnetwork          = google_compute_subnetwork.main.id

  release_channel { channel = "REGULAR" }
  secret_manager_config { enabled = true }
  cluster_autoscaling {
    auto_provisioning_defaults {
      service_account = google_service_account.nodes.email
      oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    }
  }
  depends_on = [google_project_iam_member.nodes]
}

output "cluster" {
  value = google_container_cluster.main.name
}
