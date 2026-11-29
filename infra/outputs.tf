# Contract with the service repositories (docs/contracts.md, section 5).

output "project_id" {
  value = var.project_id
}

output "region" {
  value = var.region
}

output "auth0_domain" {
  value = var.auth0_domain
}

output "auth0_issuer" {
  value = "https://${var.auth0_domain}/"
}

output "artifact_registry" {
  value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.services.repository_id}"
}

output "runtime_service_accounts" {
  value = { for name, sa in google_service_account.runtime : name => sa.email }
}

output "ci_service_accounts" {
  value = { for name, sa in google_service_account.ci : name => sa.email }
}

output "workload_identity_provider" {
  value = google_iam_workload_identity_pool_provider.github.name
}

output "web_bucket" {
  value = google_storage_bucket.web.name
}

output "hosts" {
  value = { for name, host in local.hosts : name => host if name != "www" }
}

output "load_balancer_ip" {
  value = google_compute_global_address.edge.address
}

output "terraform_ci_client_id" {
  value = auth0_client.terraform_ci.client_id
}

output "terraform_ci_client_secret" {
  value     = auth0_client_credentials.terraform_ci.client_secret
  sensitive = true
}

output "mcp_load_balancer_ip" {
  value = google_compute_global_address.mcp.address
}
