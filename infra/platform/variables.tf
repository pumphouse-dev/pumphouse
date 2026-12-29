variable "installation" {
  description = "The path of installation.yaml."
  type        = string
}

variable "state_bucket" {
  description = "The bucket that holds the state of every stack."
  type        = string
}

variable "signing_key" {
  description = "The version of the GitHub App's key in Cloud KMS that signs."
  type        = string
}

variable "images" {
  description = "The exact image of each of Pumphouse's own programs."
  type        = object({ app = string, controller = string, runner = string, sandbox = string, proxy = string })
}

data "terraform_remote_state" "edge" {
  backend = "gcs"
  config  = { bucket = var.state_bucket, prefix = "edge" }
}

data "terraform_remote_state" "data" {
  backend = "gcs"
  config  = { bucket = var.state_bucket, prefix = "data" }
}

data "google_project" "this" {}

locals {
  installation = yamldecode(file(var.installation))
  project      = local.installation.google_project
  region       = local.installation.region
  edge         = data.terraform_remote_state.edge.outputs
  data         = data.terraform_remote_state.data.outputs

  # A pod's identity in Google Cloud comes straight from its Kubernetes service account.
  identity = "principal://iam.googleapis.com/projects/${data.google_project.this.number}/locations/global/workloadIdentityPools/${local.project}.svc.id.goog/subject"
}
