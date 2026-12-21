variable "keycloak_client_secret" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "leier_password" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "argocd_client_secret" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "grafana_client_secret" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "immich_client_secret" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "alerta_client_secret" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "edge_client_secret" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "miniflux_client_secret" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "paperless_client_secret" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "jellyfin_client_secret" {
  type      = string
  sensitive = true
  ephemeral = true
}

# WireGuard-only hosts whose Envoy login uses the jellyfin client; from the private repo, so their names stay out of this one
variable "private_wg_hosts" {
  type    = list(string)
  default = []
}

# Non-owner users and their one-time initial passwords; from the private repo, so personal details stay out of this one
variable "extra_users" {
  type = map(object({
    first_name               = optional(string, "")
    last_name                = optional(string, "")
    email                    = string
    groups                   = list(string)
    enabled                  = optional(bool, true)
    initial_password_version = optional(string, "1")
    immich_quota_gib         = optional(number)
  }))
  default = {}
}

variable "extra_user_passwords" {
  type      = map(string)
  sensitive = true
  ephemeral = true
  default   = {}
}
