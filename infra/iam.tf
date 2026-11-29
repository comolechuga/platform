# Runtime identities of the Cloud Run services and the project roles they need.
# Services only reference them, so service CI never needs IAM admin rights.
resource "google_service_account" "runtime" {
  for_each = local.run_services

  account_id   = "run-${each.key}"
  display_name = "Cloud Run runtime for ${each.key}"
}

resource "google_project_iam_member" "runtime_api_firestore" {
  project = var.project_id
  role    = "roles/datastore.user"
  member  = google_service_account.runtime["api"].member
}

resource "google_project_iam_member" "runtime_mcp_secrets" {
  project = var.project_id
  role    = "roles/secretmanager.secretAccessor"
  member  = google_service_account.runtime["mcp"].member
}

# --- CI: platform ---------------------------------------------------------

resource "google_project_iam_member" "ci_platform_owner" {
  project = var.project_id
  role    = "roles/owner"
  member  = google_service_account.ci["platform"].member
}

# ci-platform also needs roles/dns.admin on the DNS project and
# roles/orgpolicy.policyAdmin on the organization. Those bindings are granted
# by hand during bootstrap (README.md): managing IAM outside this project would
# require ci-platform to read IAM policies there too.

# --- CI: services ---------------------------------------------------------

locals {
  service_ci_project_roles = {
    api = ["roles/run.admin", "roles/artifactregistry.writer", "roles/serviceusage.serviceUsageConsumer", "roles/datastore.owner"]
    mcp = ["roles/run.admin", "roles/artifactregistry.writer", "roles/serviceusage.serviceUsageConsumer", "roles/secretmanager.admin"]
    web = ["roles/serviceusage.serviceUsageConsumer"]
  }

  service_ci_project_bindings = {
    for pair in flatten([
      for repo, roles in local.service_ci_project_roles : [
        for role in roles : { repo = repo, role = role }
      ]
    ]) : "${pair.repo} ${pair.role}" => pair
  }
}

resource "google_project_iam_member" "ci_service" {
  for_each = local.service_ci_project_bindings

  project = var.project_id
  role    = each.value.role
  member  = google_service_account.ci[each.value.repo].member
}

# Deploying a Cloud Run service requires acting as its runtime identity.
resource "google_service_account_iam_member" "ci_acts_as_runtime" {
  for_each = local.run_services

  service_account_id = google_service_account.runtime[each.key].name
  role               = "roles/iam.serviceAccountUser"
  member             = google_service_account.ci[each.key].member
}

resource "google_storage_bucket_iam_member" "ci_web_bucket" {
  bucket = google_storage_bucket.web.name
  role   = "roles/storage.objectAdmin"
  member = google_service_account.ci["web"].member
}

# Every service CI reads all states (to use platform outputs) and writes only
# its own prefix. Reading includes secrets in other states; acceptable because
# only one person can trigger CI.
resource "google_storage_bucket_iam_member" "ci_state_read" {
  for_each = toset(["api", "web", "mcp"])

  bucket = var.state_bucket
  role   = "roles/storage.objectViewer"
  member = google_service_account.ci[each.key].member
}

resource "google_storage_bucket_iam_member" "ci_state_write_own_prefix" {
  for_each = toset(["api", "web", "mcp"])

  bucket = var.state_bucket
  role   = "roles/storage.objectAdmin"
  member = google_service_account.ci[each.key].member

  condition {
    title      = "own-state-prefix"
    expression = "resource.name.startsWith(\"projects/_/buckets/${var.state_bucket}/objects/${each.key}/\")"
  }
}
