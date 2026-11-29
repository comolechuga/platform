# One global external Application Load Balancer for every public host.
# Cloud Armor will be attached here later to restrict the MCP to known clients.

data "google_dns_managed_zone" "main" {
  project = var.dns_project_id
  name    = var.dns_zone
}

resource "google_compute_global_address" "edge" {
  name = "edge"
}

# --- Web: SPA in a public bucket ------------------------------------------

resource "random_id" "web_bucket" {
  byte_length = 3
}

resource "google_storage_bucket" "web" {
  depends_on = [google_org_policy_policy.allow_public_buckets]

  name                        = "comolechuga-web-${random_id.web_bucket.hex}"
  location                    = upper(var.region)
  uniform_bucket_level_access = true
  public_access_prevention    = "inherited"
  force_destroy               = true

  # index.html is also the not-found page so SPA routes load the app.
  website {
    main_page_suffix = "index.html"
    not_found_page   = "index.html"
  }
}

resource "google_storage_bucket_iam_member" "web_public" {
  bucket = google_storage_bucket.web.name
  role   = "roles/storage.objectViewer"
  member = "allUsers"

  depends_on = [
    google_org_policy_policy.allow_public_members,
    google_org_policy_policy.allow_public_buckets,
  ]
}

resource "google_compute_backend_bucket" "web" {
  name        = "web"
  bucket_name = google_storage_bucket.web.name
  enable_cdn  = true

  # Objects set their own Cache-Control: index.html no-cache, hashed assets immutable.
  cdn_policy {
    cache_mode        = "USE_ORIGIN_HEADERS"
    serve_while_stale = 0
  }
}

# --- Cloud Run services: serverless NEGs by service name ------------------
# The NEG can exist before the service; the backend returns 503 until then.

resource "google_compute_region_network_endpoint_group" "run" {
  for_each = local.run_services

  name                  = each.key
  region                = var.region
  network_endpoint_type = "SERVERLESS"

  cloud_run {
    service = each.key
  }
}

resource "google_compute_backend_service" "run" {
  for_each = local.run_services

  name                  = each.key
  load_balancing_scheme = "EXTERNAL_MANAGED"
  protocol              = "HTTPS"

  backend {
    group = google_compute_region_network_endpoint_group.run[each.key].id
  }

  # mTLS verdict from the MCP edge (mcp_edge.tf). The load balancer overwrites
  # client-sent headers with the same names, so the backend can trust them.
  custom_request_headers = each.key == "mcp" ? local.mtls_request_headers : null
}

# --- Routing --------------------------------------------------------------

resource "google_compute_url_map" "https" {
  name            = "edge-https"
  default_service = google_compute_backend_bucket.web.id

  host_rule {
    hosts        = [local.hosts.web]
    path_matcher = "web"
  }
  path_matcher {
    name            = "web"
    default_service = google_compute_backend_bucket.web.id
  }

  host_rule {
    hosts        = [local.hosts.www]
    path_matcher = "www"
  }
  path_matcher {
    name = "www"
    # No https_redirect: the request is already HTTPS, and setting it makes
    # the load balancer add an explicit ":443" to the Location header.
    default_url_redirect {
      host_redirect          = local.hosts.web
      redirect_response_code = "MOVED_PERMANENTLY_DEFAULT"
      strip_query            = false
    }
  }

  dynamic "host_rule" {
    for_each = local.run_services
    content {
      hosts        = [local.hosts[host_rule.key]]
      path_matcher = host_rule.key
    }
  }
  dynamic "path_matcher" {
    for_each = local.run_services
    content {
      name            = path_matcher.key
      default_service = google_compute_backend_service.run[path_matcher.key].id
    }
  }
}

# The name changes with the domain list so a new certificate is created
# before the old one is removed.
resource "random_id" "certificate" {
  byte_length = 2
  keepers = {
    domains = join(",", sort(values(local.hosts)))
  }
}

resource "google_compute_managed_ssl_certificate" "edge" {
  name = "edge-${random_id.certificate.hex}"

  managed {
    domains = sort(values(local.hosts))
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Certificate for the shared edge only (without the MCP host). It is attached
# next to the previous certificate until it is ACTIVE, then the previous one is
# removed, so web and api never serve without a valid certificate.
resource "random_id" "certificate_main" {
  byte_length = 2
  keepers = {
    domains = join(",", sort(values(local.main_hosts)))
  }
}

resource "google_compute_managed_ssl_certificate" "main" {
  name = "edge-main-${random_id.certificate_main.hex}"

  managed {
    domains = sort(values(local.main_hosts))
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_target_https_proxy" "edge" {
  name    = "edge-https"
  url_map = google_compute_url_map.https.id
  ssl_certificates = [
    google_compute_managed_ssl_certificate.main.id,
    google_compute_managed_ssl_certificate.edge.id,
  ]
}

resource "google_compute_global_forwarding_rule" "https" {
  name                  = "edge-https"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_address            = google_compute_global_address.edge.id
  port_range            = "443"
  target                = google_compute_target_https_proxy.edge.id
}

# HTTP only redirects to HTTPS.
resource "google_compute_url_map" "http_redirect" {
  name = "edge-http-redirect"

  default_url_redirect {
    https_redirect         = true
    redirect_response_code = "MOVED_PERMANENTLY_DEFAULT"
    strip_query            = false
  }
}

resource "google_compute_target_http_proxy" "edge" {
  name    = "edge-http"
  url_map = google_compute_url_map.http_redirect.id
}

resource "google_compute_global_forwarding_rule" "http" {
  name                  = "edge-http"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_address            = google_compute_global_address.edge.id
  port_range            = "80"
  target                = google_compute_target_http_proxy.edge.id
}

# --- DNS: only the PoC hosts; the zone and email records are manual --------

resource "google_dns_record_set" "edge" {
  for_each = local.hosts

  project      = var.dns_project_id
  managed_zone = data.google_dns_managed_zone.main.name
  name         = "${each.value}."
  type         = "A"
  ttl          = 300
  rrdatas      = [google_compute_global_address.edge.address]
}
