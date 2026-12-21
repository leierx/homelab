resource "keycloak_realm" "homelab" {
  realm                  = "homelab"
  enabled                = true
  display_name           = "homelab"
  registration_allowed   = false
  reset_password_allowed = false
  verify_email           = false

  # 12 h, so kubectl's refresh token (client kubernetes) lives that long
  sso_session_idle_timeout = "12h"
  sso_session_max_lifespan = "12h"

  web_authn_policy {
    relying_party_entity_name = "homelab"
  }

  # the password history stops a quick change back
  password_policy = "length(16) and notUsername(1) and passwordHistory(5)"

  # the strategy is explicit, not inherited
  security_defenses {
    brute_force_detection {
      permanent_lockout                = false
      brute_force_strategy             = "MULTIPLE"
      max_temporary_lockouts           = 0
      max_login_failures               = 10
      max_secondary_auth_failures      = 0
      wait_increment_seconds           = 60
      quick_login_check_milli_seconds  = 1000
      minimum_quick_login_wait_seconds = 60
      max_failure_wait_seconds         = 900
      failure_reset_time_seconds       = 43200
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "keycloak_realm_events" "homelab" {
  realm_id = keycloak_realm.homelab.id

  events_enabled               = true
  admin_events_enabled         = true
  admin_events_details_enabled = false
  events_expiration            = 90 * 24 * 3600
  # new realms get jboss-logging by default; this resource would remove it otherwise
  events_listeners = ["jboss-logging"]
}

# drop offline_access and account console roles (account console is closed; self-service uses kc_action)
resource "keycloak_default_roles" "homelab" {
  realm_id      = keycloak_realm.homelab.id
  default_roles = ["uma_authorization"]
}

# explicit user profile so Keycloak keeps admin-managed attributes like immich_quota while blocking unmanaged ones
resource "keycloak_realm_user_profile" "homelab" {
  realm_id                   = keycloak_realm.homelab.id
  unmanaged_attribute_policy = "DISABLED"

  attribute {
    name         = "username"
    display_name = "$${username}"
    permissions {
      view = ["admin", "user"]
      edit = ["admin"]
    }
    validator {
      name = "length"
      config = {
        min = "3"
        max = "255"
      }
    }
    validator {
      name = "username-prohibited-characters"
    }
    validator {
      name = "up-username-not-idn-homograph"
    }
  }

  attribute {
    name               = "email"
    display_name       = "$${email}"
    required_for_roles = ["user"]
    permissions {
      view = ["admin", "user"]
      edit = ["admin"]
    }
    validator {
      name = "email"
    }
    validator {
      name = "length"
      config = {
        max = "255"
      }
    }
  }

  attribute {
    name               = "firstName"
    display_name       = "$${firstName}"
    required_for_roles = ["user"]
    permissions {
      view = ["admin", "user"]
      edit = ["admin"]
    }
    validator {
      name = "length"
      config = {
        max = "255"
      }
    }
    validator {
      name = "person-name-prohibited-characters"
    }
  }

  attribute {
    name               = "lastName"
    display_name       = "$${lastName}"
    required_for_roles = ["user"]
    permissions {
      view = ["admin", "user"]
      edit = ["admin"]
    }
    validator {
      name = "length"
      config = {
        max = "255"
      }
    }
    validator {
      name = "person-name-prohibited-characters"
    }
  }

  attribute {
    name         = "immich_quota"
    display_name = "Immich storage quota (GiB)"
    permissions {
      view = ["admin"]
      edit = ["admin"]
    }
    validator {
      name = "integer"
      config = {
        min = "-1"
      }
    }
  }

  group {
    name                = "user-metadata"
    display_header      = "User metadata"
    display_description = "Attributes, which refer to user metadata"
  }
}
