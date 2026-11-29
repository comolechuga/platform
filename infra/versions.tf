terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 7.0"
    }
    auth0 = {
      source  = "auth0/auth0"
      version = "~> 1.63"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # The state bucket is the single bootstrap resource, created by hand.
  # Every repository uses it with its own prefix.
  backend "gcs" {
    bucket = "lettuce-mcp-tfstate"
    prefix = "platform"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region

  billing_project       = var.project_id
  user_project_override = true
}

# CI passes AUTH0_CLIENT_ID and AUTH0_CLIENT_SECRET (client terraform-ci).
# Local plans use the Auth0 CLI session: -var auth0_cli_login=true.
provider "auth0" {
  domain    = var.auth0_domain
  cli_login = var.auth0_cli_login
}
