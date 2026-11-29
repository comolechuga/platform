# The organization restricts IAM members to its own Workspace customer
# (iam.allowedPolicyMemberDomains). The load balancer reaches Cloud Run without
# a Google identity, and the web bucket is public, so this project allows
# `allUsers`. Access to protected data is enforced by OAuth in each API.
resource "google_org_policy_policy" "allow_public_members" {
  name   = "projects/${var.project_id}/policies/iam.allowedPolicyMemberDomains"
  parent = "projects/${var.project_id}"

  spec {
    rules {
      allow_all = "TRUE"
    }
  }
}

resource "google_artifact_registry_repository" "services" {
  location      = var.region
  repository_id = "services"
  format        = "DOCKER"
  description   = "Container images of the PoC services: <registry>/<service>:<git sha>."
}

# The organization enforces public access prevention on buckets. The SPA
# bucket must be publicly readable through the load balancer's backend bucket.
resource "google_org_policy_policy" "allow_public_buckets" {
  name   = "projects/${var.project_id}/policies/storage.publicAccessPrevention"
  parent = "projects/${var.project_id}"

  spec {
    rules {
      enforce = "FALSE"
    }
  }
}
