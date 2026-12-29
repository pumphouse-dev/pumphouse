terraform {
  required_version = "~> 1.17"
  required_providers {
    google     = { source = "hashicorp/google", version = "8.12.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "3.6.0" }
  }
  backend "gcs" { prefix = "platform" }
}

provider "google" {
  project = local.project
  region  = local.region
}

data "google_client_config" "owner" {}

provider "kubernetes" {
  host                   = "https://${google_container_cluster.main.endpoint}"
  token                  = data.google_client_config.owner.access_token
  cluster_ca_certificate = base64decode(google_container_cluster.main.master_auth[0].cluster_ca_certificate)
}
