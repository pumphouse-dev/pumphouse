terraform {
  required_version = "~> 1.17"
  required_providers {
    google = { source = "hashicorp/google", version = "8.12.0" }
    random = { source = "hashicorp/random", version = "~> 3.7" }
  }
  backend "gcs" { prefix = "data" }
}

provider "google" {
  project = local.project
  region  = local.region

  # The budget API needs to know which project is asking.
  user_project_override = true
  billing_project       = local.project
}
