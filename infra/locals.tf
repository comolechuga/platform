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

  # Hosts served by the shared edge. The MCP has its own edge with mTLS
  # (mcp_edge.tf) so that the client certificate request never reaches browsers.
  main_hosts        = { for name, host in local.hosts : name => host if name != "mcp" }
  main_run_services = setsubtract(local.run_services, ["mcp"])
}
