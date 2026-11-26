output "vms" {
  description = "Managed workload VMs and their declared inventory metadata."
  value = {
    for name, vm in local.vms : name => {
      id      = vmworkstation_vm.workload[name].id
      name    = name
      path    = vm.path
      image   = vm.image
      groups  = vm.groups
      ip      = vm.ip
      network = vm.network
    }
  }
}
