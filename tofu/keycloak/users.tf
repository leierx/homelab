resource "keycloak_user" "leier" {
  realm_id       = keycloak_realm.homelab.id
  username       = "leier"
  enabled        = true
  first_name     = "Lars"
  last_name      = "Smith Eier"
  email          = "larssmitheier@protonmail.com"
  email_verified = true
  attributes = {
    immich_quota = "-1"
  }

  depends_on = [keycloak_realm_user_profile.homelab]

  # written once at creation; bump value_wo_version to reset it
  initial_password {
    value_wo         = var.leier_password
    value_wo_version = "1"
    temporary        = true
  }

  lifecycle {
    # Keycloak drops UPDATE_PASSWORD after the first change; declaring it would add it back
    ignore_changes = [required_actions]
  }
}

resource "keycloak_user_groups" "leier" {
  realm_id = keycloak_realm.homelab.id
  user_id  = keycloak_user.leier.id
  group_ids = [
    for group in [
      "alerta-admin",
      "argocd-admin",
      "grafana-admin",
      "immich-admin",
      "jellyfin-admin",
      "keycloak-viewer",
      "kubernetes-admin",
      "miniflux-admin",
      "opencloud-admin",
      "paperless-admin",
    ] : keycloak_group.apps[group].id
  ]
}

resource "keycloak_user" "extra" {
  for_each = var.extra_users

  realm_id       = keycloak_realm.homelab.id
  username       = each.key
  enabled        = each.value.enabled
  first_name     = each.value.first_name
  last_name      = each.value.last_name
  email          = each.value.email
  email_verified = true
  attributes = each.value.immich_quota_gib != null ? {
    immich_quota = tostring(each.value.immich_quota_gib)
  } : {}

  depends_on = [keycloak_realm_user_profile.homelab]

  # written once at creation; bump initial_password_version to reset it
  initial_password {
    value_wo         = var.extra_user_passwords[each.key]
    value_wo_version = each.value.initial_password_version
    temporary        = true
  }

  lifecycle {
    # Keycloak drops UPDATE_PASSWORD after the first change; declaring it would add it back
    ignore_changes = [required_actions]
  }
}

resource "keycloak_user_groups" "extra" {
  for_each = var.extra_users

  realm_id  = keycloak_realm.homelab.id
  user_id   = keycloak_user.extra[each.key].id
  group_ids = [for group in each.value.groups : keycloak_group.apps[group].id]
}
