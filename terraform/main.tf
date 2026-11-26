locals {
  vms = {
    for name, vm in var.vms : name => merge(vm, {
      image   = coalesce(vm.image, var.default_image)
      network = coalesce(vm.network, var.default_network)
      gateway = vm.ip == null ? null : (vm.gateway == null ? var.default_gateway : vm.gateway)
      dns     = vm.ip == null ? [] : coalesce(vm.dns, var.default_dns)
      path    = "${var.vm_root}/${name}/${name}.vmx"
    })
  }
}

resource "terraform_data" "base" {
  for_each = local.vms
  triggers_replace = {
    image      = each.value.image
    source     = var.base_vms[each.value.image]
    generation = lookup(var.base_generations, each.value.image, "")
  }
}

# The 1.x provider publishes vmworkstation_vm. Its path is state metadata.
resource "vmworkstation_vm" "workload" {
  for_each      = local.vms
  sourceid      = var.base_vms[each.value.image].id
  denomination = each.key
  path         = each.value.path
  processors   = each.value.processors
  memory       = each.value.memory_mb
  state        = contains(var.power_on_vms, each.key) ? "on" : lookup(var.live_power_states, each.key, "off")

  lifecycle {
    replace_triggered_by = [terraform_data.base[each.key]]
  }
}

resource "terraform_data" "bootstrap" {
  for_each = local.vms
  triggers_replace = {
    id      = vmworkstation_vm.workload[each.key].id
    image   = each.value.image
    network = each.value.network
    ip      = each.value.ip
    gateway = each.value.gateway
    dns     = each.value.dns
    disk_gb = each.value.disk_gb
    path    = each.value.path
  }

  provisioner "local-exec" {
    interpreter = ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"]
    command     = "${var.repo_dir}/lib/bootstrap-clone.ps1"
    environment = {
      LAB_BOOTSTRAP_JSON = jsonencode(merge(self.triggers_replace, {
        name        = each.key
        vm_root     = var.vm_root
        private_dir = var.private_dir
        vmrest_url  = var.vmrest_url
      }))
    }
  }
}
