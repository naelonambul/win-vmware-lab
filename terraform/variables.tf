variable "vmrest_url" {
  type = string
}

variable "vmrest_user" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "vmrest_password" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "vm_root" {
  type = string
}

variable "private_dir" {
  type = string
}

variable "repo_dir" {
  type = string
}

variable "default_image" {
  type = string
}

variable "default_network" {
  type = string
}

variable "default_gateway" {
  type     = string
  default  = null
  nullable = true
}

variable "default_dns" {
  type    = list(string)
  default = []
}

variable "base_vms" {
  type = map(object({
    id   = string
    name = string
    path = string
  }))
}

variable "base_generations" {
  type    = map(string)
  default = {}
}

variable "power_on_vms" {
  type    = set(string)
  default = []
}

variable "live_power_states" {
  type    = map(string)
  default = {}
}

variable "vms" {
  type = map(object({
    image      = optional(string)
    processors = number
    memory_mb  = number
    disk_gb    = optional(number)
    groups     = optional(list(string), [])
    ip         = optional(string)
    gateway    = optional(string)
    dns        = optional(list(string))
    network    = optional(string)
  }))
}
