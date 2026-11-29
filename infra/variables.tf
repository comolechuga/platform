variable "project_id" {
  description = "GCP project that hosts every PoC service."
  type        = string
}

variable "project_number" {
  description = "Number of var.project_id. Used in Workload Identity principals."
  type        = string
}

variable "organization_id" {
  description = "GCP organization ID."
  type        = string
}

variable "region" {
  description = "Single region for every regional resource."
  type        = string
  default     = "us-central1"
}

variable "dns_project_id" {
  description = "Project that owns the Cloud DNS zone. The zone is not managed here."
  type        = string
}

variable "dns_zone" {
  description = "Name of the Cloud DNS managed zone for var.domain."
  type        = string
}

variable "domain" {
  description = "Apex domain. The SPA is served here; services use subdomains."
  type        = string
}

variable "state_bucket" {
  description = "Terraform state bucket shared by every repository (created by hand)."
  type        = string
}

variable "github" {
  description = "GitHub organization allowed to use Workload Identity Federation, and the only user whose workflow runs may authenticate."
  type = object({
    org      = string
    org_id   = string
    actor_id = string
  })
}

variable "auth0_domain" {
  description = "Auth0 tenant domain."
  type        = string
}

variable "auth0_cli_login" {
  description = "Use the Auth0 CLI session instead of client credentials (local plans)."
  type        = bool
  default     = false
}
