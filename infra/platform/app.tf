locals {
  prices = local.installation.model.prices
  app_config = {
    domain                 = local.installation.domain
    organization           = local.installation.organization
    owner_github_id        = local.installation.owner.github_id
    owner_google_account   = local.installation.owner.google_account
    model                  = local.installation.model.name
    prices                 = { for kind, dollars in local.prices : kind => floor(dollars * 1000000 + 0.5) }
    accepted_workflow      = local.installation.accepted_workflow
    cluster_issuer         = "https://container.googleapis.com/v1/projects/${local.project}/locations/${local.region}/clusters/${google_container_cluster.main.name}"
    google_project         = local.project
    google_project_number  = tostring(data.google_project.this.number)
    region                 = local.region
    github_app_id          = local.installation.github.app_id
    github_client_id       = local.installation.github.app_client_id
    github_installation_id = local.installation.github.app_installation_id
    oauth_client_id        = local.installation.github.oauth_client_id
    turnstile_site_key     = local.edge.turnstile_site_key
    signing_key            = var.signing_key
  }
}

resource "kubernetes_persistent_volume_v1" "database" {
  metadata { name = "pumphouse-database" }
  spec {
    capacity                         = { storage = "10Gi" }
    access_modes                     = ["ReadWriteOncePod"]
    persistent_volume_reclaim_policy = "Retain"
    storage_class_name               = "pumphouse-database"
    persistent_volume_source {
      csi {
        driver        = "pd.csi.storage.gke.io"
        volume_handle = local.data.database_disk
        fs_type       = "ext4"
      }
    }
    node_affinity {
      required {
        node_selector_term {
          match_expressions {
            key      = "topology.gke.io/zone"
            operator = "In"
            values   = [local.installation.zone]
          }
        }
      }
    }
  }
}

resource "kubernetes_persistent_volume_claim_v1" "database" {
  metadata {
    name      = "database"
    namespace = kubernetes_namespace_v1.all["app"].metadata[0].name
  }
  spec {
    access_modes       = ["ReadWriteOncePod"]
    storage_class_name = "pumphouse-database"
    volume_name        = kubernetes_persistent_volume_v1.database.metadata[0].name
    resources { requests = { storage = "10Gi" } }
  }
}

# There is one pod, because SQLite allows one writer. A new version starts only after the old one stops.
resource "kubernetes_deployment_v1" "app" {
  # Autopilot adds these to every pod, and Terraform would take them away again.
  lifecycle {
    ignore_changes = [
      spec[0].template[0].metadata[0].annotations["autopilot.gke.io/selector-toleration"],
      spec[0].template[0].spec[0].toleration,
    ]
  }
  metadata {
    name      = "app"
    namespace = kubernetes_namespace_v1.all["app"].metadata[0].name
  }
  timeouts {
    create = "15m"
    update = "15m"
  }
  spec {
    replicas = 1
    strategy { type = "Recreate" }
    selector { match_labels = { app = "app" } }
    template {
      metadata { labels = { app = "app" } }
      spec {
        service_account_name             = kubernetes_service_account_v1.all["app"].metadata[0].name
        automount_service_account_token  = false
        enable_service_links             = false
        termination_grace_period_seconds = 25
        node_selector                    = { "cloud.google.com/gke-spot" = "true" }
        security_context {
          run_as_non_root = true
          run_as_user     = 10001
          fs_group        = 10001
          seccomp_profile { type = "RuntimeDefault" }
        }
        container {
          name  = "app"
          image = var.images.app
          env {
            name  = "PUMPHOUSE_CONFIG"
            value = jsonencode(local.app_config)
          }
          port { container_port = 4000 }
          port { container_port = 4001 }
          security_context {
            allow_privilege_escalation = false
            run_as_non_root            = true
            read_only_root_filesystem  = true
            capabilities { drop = ["ALL"] }
          }
          startup_probe {
            tcp_socket { port = 4000 }
            period_seconds    = 2
            failure_threshold = 60
          }
          readiness_probe {
            tcp_socket { port = 4000 }
            period_seconds = 5
          }
          liveness_probe {
            tcp_socket { port = 4000 }
            period_seconds    = 10
            failure_threshold = 6
          }
          resources {
            requests = { cpu = "100m", memory = "512Mi", ephemeral-storage = "1Gi" }
            limits   = { memory = "512Mi", ephemeral-storage = "1Gi" }
          }
          volume_mount {
            name       = "database"
            mount_path = "/data"
          }
          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }
        volume {
          name = "database"
          persistent_volume_claim { claim_name = kubernetes_persistent_volume_claim_v1.database.metadata[0].name }
        }
        volume {
          name = "tmp"
          empty_dir {}
        }
      }
    }
  }
  depends_on = [
    google_kms_crypto_key_iam_member.app,
    google_secret_manager_secret_iam_member.readers,
    kubernetes_manifest.rules,
  ]
}

resource "kubernetes_service_v1" "app" {
  metadata {
    name      = "app"
    namespace = kubernetes_namespace_v1.all["app"].metadata[0].name
  }
  spec {
    selector = { app = "app" }
    port {
      name = "main"
      port = 4000
    }
    port {
      name = "internal"
      port = 4001
    }
  }
}
