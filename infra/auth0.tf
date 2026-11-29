# Tenant-wide settings and connections. Resource servers and application
# clients belong to the service repositories (see docs/contracts.md).

resource "auth0_tenant" "this" {
  # Accept the RFC 8707 `resource` parameter when no `audience` is sent.
  resource_parameter_profile = "compatibility"

  # CIMD with self-registration: clients such as ChatGPT register on their
  # first authorization request.
  client_id_metadata_document_supported                      = true
  client_id_metadata_document_dynamic_registration_supported = true

  flags {
    # Open Dynamic Client Registration, used by local tools such as the MCP Inspector.
    enable_dynamic_client_registration = true
  }
}

# Google social login. No client_id/secret: uses Auth0 developer keys.
# Domain connections, because third-party clients can only use those.
resource "auth0_connection" "google" {
  name                 = "google-oauth2"
  strategy             = "google-oauth2"
  is_domain_connection = true

  options {
    scopes = ["email", "profile"]
  }
}

resource "auth0_connection" "password" {
  name                 = "Username-Password-Authentication"
  strategy             = "auth0"
  is_domain_connection = true

  options {
    brute_force_protection = true

    authentication_methods {
      passkey {
        enabled = false
      }
      password {
        api_behavior    = "required"
        enabled         = true
        signup_behavior = "allow"
      }
    }

    mfa {
      active                 = true
      return_enroll_settings = true
    }

    passkey_options {
      challenge_ui                   = "both"
      local_enrollment_enabled       = true
      progressive_enrollment_enabled = true
    }

    password_options {
      complexity {
        character_type_rule   = "all"
        identical_characters  = "allow"
        max_length_exceeded   = "error"
        min_length            = 15
        sequential_characters = "allow"
      }
      dictionary {
        active  = false
        default = "en_100k"
      }
      history {
        active = false
        size   = 3
      }
      profile_data {
        active         = false
        blocked_fields = ["email", "name", "nickname", "phone_number", "user_metadata.first", "user_metadata.last", "user_metadata.name", "username"]
      }
    }
  }
}

# --- Machine-to-machine client used by Terraform in CI ----------------------
# Its secret is copied by hand into the AUTH0_CLIENT_SECRET Actions secret of
# every repository (see README.md).

resource "auth0_client" "terraform_ci" {
  name        = "terraform-ci"
  description = "Terraform in GitHub Actions (comolechuga org)."
  app_type    = "non_interactive"
  grant_types = ["client_credentials"]
}

resource "auth0_client_credentials" "terraform_ci" {
  client_id             = auth0_client.terraform_ci.client_id
  authentication_method = "client_secret_post"
}

resource "auth0_client_grant" "terraform_ci" {
  client_id = auth0_client.terraform_ci.client_id
  audience  = "https://${var.auth0_domain}/api/v2/"
  scopes = [
    "read:tenant_settings", "update:tenant_settings",
    "read:connections", "create:connections", "update:connections", "delete:connections",
    "read:connections_options", "update:connections_options",
    "read:clients", "create:clients", "update:clients", "delete:clients",
    "read:client_keys", "update:client_keys",
    "read:client_credentials", "create:client_credentials", "update:client_credentials", "delete:client_credentials",
    "read:resource_servers", "create:resource_servers", "update:resource_servers", "delete:resource_servers",
    "read:client_grants", "create:client_grants", "update:client_grants", "delete:client_grants",
  ]
}
