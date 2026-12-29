# A test compares this file with a fixed list, so the controller cannot gain a permission unnoticed.
locals {
  controller_role = jsondecode(file("${path.module}/controller_role.json"))
  controller      = kubernetes_service_account_v1.all["controller"].metadata[0]
}

resource "kubernetes_cluster_role_v1" "controller" {
  metadata { name = "pumphouse-controller" }
  dynamic "rule" {
    for_each = local.controller_role.cluster
    content {
      api_groups = rule.value.apiGroups
      resources  = rule.value.resources
      verbs      = rule.value.verbs
    }
  }
}

resource "kubernetes_cluster_role_binding_v1" "controller" {
  metadata { name = "pumphouse-controller" }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.controller.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = local.controller.name
    namespace = local.controller.namespace
  }
}

resource "kubernetes_role_v1" "controller" {
  for_each = toset(["edge", "runs"])
  metadata {
    name      = "pumphouse-controller"
    namespace = kubernetes_namespace_v1.all[each.value].metadata[0].name
  }
  dynamic "rule" {
    for_each = local.controller_role[each.value]
    content {
      api_groups     = rule.value.apiGroups
      resources      = rule.value.resources
      resource_names = lookup(rule.value, "resourceNames", null)
      verbs          = rule.value.verbs
    }
  }
}

resource "kubernetes_role_binding_v1" "controller" {
  for_each = kubernetes_role_v1.controller
  metadata {
    name      = "pumphouse-controller"
    namespace = each.value.metadata[0].namespace
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = each.value.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = local.controller.name
    namespace = local.controller.namespace
  }
}

# Kubernetes roles cannot name namespaces that do not exist yet, so the cluster also refuses any
# change by the controller outside project namespaces, runs, and the table of routes.
resource "kubernetes_manifest" "controller_limits" {
  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicy"
    metadata   = { name = "pumphouse-controller" }
    spec = {
      failurePolicy = "Fail"
      matchConstraints = {
        resourceRules = [
          {
            apiGroups = [""], apiVersions = ["*"], operations = ["CREATE", "UPDATE", "DELETE"]
            resources = ["configmaps", "namespaces", "pods", "resourcequotas", "services"]
          },
          { apiGroups = ["apps"], apiVersions = ["*"], operations = ["CREATE", "UPDATE", "DELETE"], resources = ["deployments"] },
          { apiGroups = ["networking.k8s.io"], apiVersions = ["*"], operations = ["CREATE", "UPDATE", "DELETE"], resources = ["networkpolicies"] },
        ]
      }
      matchConditions = [{
        name       = "controller"
        expression = "request.userInfo.username == 'system:serviceaccount:${local.controller.namespace}:${local.controller.name}'"
      }]
      validations = [
        {
          message    = "The controller cannot change this namespace."
          expression = "request.resource.resource == 'namespaces' ? request.name.matches('^p-[a-z][a-z0-9-]*-(preview|staging|production)$') : (request.namespace.startsWith('p-') || request.namespace == 'runs' || (request.namespace == 'edge' && request.resource.resource == 'configmaps' && request.name == 'routes'))"
        },
        {
          message    = "The controller can run pods only under gVisor."
          expression = "request.operation == 'DELETE' || !(request.resource.resource in ['pods', 'deployments']) || (request.resource.resource == 'pods' ? object.spec.?runtimeClassName : object.spec.template.spec.?runtimeClassName).orValue('') == 'gvisor'"
        },
      ]
    }
  }
}

resource "kubernetes_manifest" "controller_limits_binding" {
  manifest = {
    apiVersion = "admissionregistration.k8s.io/v1"
    kind       = "ValidatingAdmissionPolicyBinding"
    metadata   = { name = "pumphouse-controller" }
    spec       = { policyName = kubernetes_manifest.controller_limits.manifest.metadata.name, validationActions = ["Deny"] }
  }
}
