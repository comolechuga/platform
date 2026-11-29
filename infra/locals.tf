locals {
  # Repositories with a CI service account. Each one can impersonate only its own.
  repositories = toset(["platform", "api", "web", "mcp"])

  # Services that run on Cloud Run behind the load balancer.
  run_services = toset(["api", "mcp"])

  hosts = {
    web = var.domain
    www = "www.${var.domain}"
    api = "api.${var.domain}"
    mcp = "mcp.${var.domain}"
  }
}
