# GitHub Actions authenticate with OIDC tokens; no service account keys.
#
# Deleted pools and providers stay reserved for 30 days. After a destroy,
# re-applying within that window needs `gcloud iam workload-identity-pools
# undelete` first.
resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "github"
  display_name              = "GitHub Actions"
  description               = "Workflows of the ${var.github.org} organization."
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "GitHub OIDC"

  attribute_mapping = {
    "google.subject"                = "assertion.sub"
    "attribute.repository"          = "assertion.repository"
    "attribute.repository_owner_id" = "assertion.repository_owner_id"
    "attribute.actor_id"            = "assertion.actor_id"
  }

  # Only runs in the organization's repositories AND started by the one
  # allowed user get credentials. Numeric IDs survive renames. A re-run by
  # another member keeps the original actor, which is accepted.
  attribute_condition = join(" && ", [
    "assertion.repository_owner_id == '${var.github.org_id}'",
    "assertion.actor_id == '${var.github.actor_id}'",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "ci" {
  for_each = local.repositories

  account_id   = "ci-${each.key}"
  display_name = "CI for ${var.github.org}/${each.key}"
}

# Each repository can impersonate only its own CI service account.
resource "google_service_account_iam_member" "ci_workload_identity" {
  for_each = local.repositories

  service_account_id = google_service_account.ci[each.key].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository/${var.github.org}/${each.key}"
}
