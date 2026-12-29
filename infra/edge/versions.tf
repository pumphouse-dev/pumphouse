terraform {
  required_version = "~> 1.17"
  required_providers {
    cloudflare = { source = "cloudflare/cloudflare", version = "5.30.0" }
    random     = { source = "hashicorp/random", version = "~> 3.7" }
  }
  backend "gcs" { prefix = "edge" }
}

# The owner's API token comes from CLOUDFLARE_API_TOKEN and is stored nowhere.
provider "cloudflare" {}
