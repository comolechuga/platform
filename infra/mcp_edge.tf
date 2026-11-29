# Dedicated edge for the MCP with mutual TLS. Only ChatGPT may use the
# production MCP: it presents an OpenAI-managed client certificate
# (https://developers.openai.com/plugins/build/auth, "Mutual TLS").
#
# The load balancer validates the chain against OpenAI's CAs but cannot check
# the leaf SAN, so it runs in ALLOW_INVALID_OR_MISSING_CLIENT_CERT mode and
# forwards its verdict in request headers. The MCP enforces it: verified chain
# AND SAN dnsName mtls.prod.connectors.openai.com, except for the public
# discovery paths (see the mcp repository, MTLS_MODE).

locals {
  mtls_request_headers = [
    "X-Client-Cert-Present:{client_cert_present}",
    "X-Client-Cert-Chain-Verified:{client_cert_chain_verified}",
    "X-Client-Cert-Error:{client_cert_error}",
    "X-Client-Cert-Dnsname-Sans:{client_cert_dnsname_sans}",
  ]
}

resource "google_certificate_manager_trust_config" "openai_connectors" {
  name        = "openai-connectors"
  location    = "global"
  description = "OpenAI-managed client certificates presented by ChatGPT to MCP servers."

  trust_stores {
    trust_anchors {
      pem_certificate = file("${path.module}/mtls/openai-root-ca.pem")
    }
    intermediate_cas {
      pem_certificate = file("${path.module}/mtls/openai-connectors-mtls-ca.pem")
    }
  }
}

resource "google_network_security_server_tls_policy" "mcp" {
  name        = "mcp-mtls"
  location    = "global"
  description = "Request a client certificate and forward the verdict to the MCP."

  mtls_policy {
    client_validation_mode = "ALLOW_INVALID_OR_MISSING_CLIENT_CERT"
    # The API stores the project number; using the ID would cause a perpetual diff.
    client_validation_trust_config = "projects/${var.project_number}/locations/global/trustConfigs/${google_certificate_manager_trust_config.openai_connectors.name}"
  }
}

# --- Server certificate: DNS authorization, issued before the DNS cutover ---

resource "google_certificate_manager_dns_authorization" "mcp" {
  name   = "mcp"
  domain = local.hosts.mcp
}

resource "google_dns_record_set" "mcp_dns_authorization" {
  project      = var.dns_project_id
  managed_zone = data.google_dns_managed_zone.main.name
  name         = google_certificate_manager_dns_authorization.mcp.dns_resource_record[0].name
  type         = google_certificate_manager_dns_authorization.mcp.dns_resource_record[0].type
  ttl          = 300
  rrdatas      = [google_certificate_manager_dns_authorization.mcp.dns_resource_record[0].data]
}

resource "google_certificate_manager_certificate" "mcp" {
  name = "mcp"

  managed {
    domains            = [local.hosts.mcp]
    dns_authorizations = [google_certificate_manager_dns_authorization.mcp.id]
  }
}

resource "google_certificate_manager_certificate_map" "mcp" {
  name = "mcp"
}

resource "google_certificate_manager_certificate_map_entry" "mcp" {
  name         = "mcp"
  map          = google_certificate_manager_certificate_map.mcp.name
  hostname     = local.hosts.mcp
  certificates = [google_certificate_manager_certificate.mcp.id]
}

# --- Load balancer -----------------------------------------------------------

resource "google_compute_global_address" "mcp" {
  name = "edge-mcp"
}

resource "google_compute_url_map" "mcp" {
  name            = "edge-mcp-https"
  default_service = google_compute_backend_service.run["mcp"].id
}

resource "google_compute_target_https_proxy" "mcp" {
  name              = "edge-mcp-https"
  url_map           = google_compute_url_map.mcp.id
  certificate_map   = "//certificatemanager.googleapis.com/${google_certificate_manager_certificate_map.mcp.id}"
  server_tls_policy = google_network_security_server_tls_policy.mcp.id

  depends_on = [google_certificate_manager_certificate_map_entry.mcp]
}

resource "google_compute_global_forwarding_rule" "mcp_https" {
  name                  = "edge-mcp-https"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_address            = google_compute_global_address.mcp.id
  port_range            = "443"
  target                = google_compute_target_https_proxy.mcp.id
}

resource "google_compute_target_http_proxy" "mcp" {
  name    = "edge-mcp-http"
  url_map = google_compute_url_map.http_redirect.id
}

resource "google_compute_global_forwarding_rule" "mcp_http" {
  name                  = "edge-mcp-http"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_address            = google_compute_global_address.mcp.id
  port_range            = "80"
  target                = google_compute_target_http_proxy.mcp.id
}
