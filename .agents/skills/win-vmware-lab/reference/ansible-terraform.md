# Ansible and Terraform deployment

Use [Topology and explicit configuration](topology.md) to identify the nodes and endpoints. Use [Deployment and validation](deployment.md) to establish which components must be ready before others start. Preserve the repository's existing playbook entry points, inventory groups, and tooling.

## Pass live inventory to Ansible

1. Declare VM identity, resources, disks, network attachment, and role membership through the infrastructure tooling. Keep a stable node name or ID across boots. Review the Terraform plan before applying infrastructure changes and investigate unexpected replacement or deletion. For power-only operations use the existing provider or hypervisor workflow, with one owner of each VM's power state. If Terraform manages that state, coordinate external transitions with the Terraform workflow so a later apply does not undo them. [Terraform plan](https://developer.hashicorp.com/terraform/cli/commands/plan)
2. For generic automation, export a named, non-secret output such as `terraform output -json ansible_nodes` for declared identity and placement. Join it by stable name or ID with the live discovery result after boot. Terraform outputs come from state and DHCP leases can change independently. Collect the current address on the intended network and preserve the SSH host key association to the VM's identity. [Terraform output](https://developer.hashicorp.com/terraform/cli/commands/output)
3. Generate inventory with stable host aliases, role groups, and the current `ansible_host`. Set a separate service address when peers use a different interface. Verify the required role members, unique names and addresses, and SSH and cloud-init readiness before passing the generated inventory to Ansible. If DNS is unavailable and peers need name resolution, render an Ansible-managed `/etc/hosts` block from that inventory and preserve other entries.
4. After a boot or reboot, rediscover addresses and regenerate inventory before reconnecting. Reconcile bind and advertised addresses, firewall allowlists, and consumer configuration that embed an old IP. Verify from an actual consumer and explicitly check the deployment scope if a required VM is off or its address is unresolved.

## Translate the service order into plays

| Stage | How to write it |
| --- | --- |
| Preflight | Check prerequisite groups and endpoints, expected OS and runtime, privilege escalation, and required mounts. Make missing groups fail explicitly even when a play targeting that group would match zero hosts. |
| Prepare | Apply service accounts, paths, verified or pinned packages, runtime settings, and templates. Prevent package auto-start where configuration is required before first start. Validate generated configuration before activation. Notify handlers on changes. Flush pending handlers before a readiness task when that task depends on the new configuration in the same play. [Ansible handlers](https://docs.ansible.com/projects/ansible/latest/playbook_guide/playbooks_handlers.html) |
| Initialize | Separate format, quorum bootstrap, and schema initialization from routine runs. Check authoritative on-disk or service state and the expected cluster identity before writing. Use the product's resume or migration procedure for an incomplete or existing deployment. Check for concurrent execution when an operation must happen only once cluster-wide. |
| Start in dependency order | Put phase boundaries in the existing entry playbook. Where stages are already separate files, order them with top-level `ansible.builtin.import_playbook`. Probe each required dependency with a bounded `until` loop, ideally from the consuming group using its route and identity. For a mandatory readiness gate, make failure stop subsequent plays with `any_errors_fatal: true`. Pick status queries that demonstrate actual readiness, such as a quorum check or an authenticated catalog query. [Ansible imports](https://docs.ansible.com/projects/ansible/latest/collections/ansible/builtin/import_playbook_module.html) · [Ansible error handling](https://docs.ansible.com/projects/ansible/latest/playbook_guide/playbooks_error_handling.html) |
| Verify | Check inventory and `ansible-playbook --syntax-check`. Use `--check` where supported and suppress diffs for sensitive tasks. On the lab topology, run a small end-to-end fixture and repeat a routine apply to check convergence and unexpected restarts. [Ansible check and diff modes](https://docs.ansible.com/projects/ansible/latest/playbook_guide/playbooks_checkmode.html) |

## Stop, resume, and reboot

For a planned full shutdown, quiesce writers and submission first. Drain or checkpoint work according to the service's procedure, then stop dependents before their dependencies. Use Ansible or the service's supported interface for the guest-level stop, then use the existing VM lifecycle command for graceful guest shutdown and verify power state from the host. Keep the management path available for the full sequence.

On resume, start the required VMs, wait for guest readiness, regenerate inventory, and bring services back in dependency order. If services start automatically at boot, check how they behave while dependencies are unavailable. Use Ansible to reconcile configuration and verify existing cluster identity, checkpoints, and downstream reads. For a rolling reboot, choose batches that preserve quorum and replicas and wait for each batch to rejoin before continuing. After an interrupted run, inspect current power, inventory, and service state before resuming the incomplete phase.

## Windows VMware workflow

Run the Windows host preflight in [SKILL.md](../SKILL.md) and use the existing `win-vmware-lab` checkout. Confirm that the chosen bridge connects to the intended LAN. For DHCP guests, discover the leases after power-on.

The lab CLI owns Terraform-managed VM power transitions. Use `lab.cmd inventory --format ansible` to inspect the live handoff. `lab.cmd configure` generates and passes inventory to `lab-controller` when it runs the playbook.

| Operation | Existing entry point |
| --- | --- |
| Preview and provision | Run `lab.cmd network` and `lab.cmd status` along with the Windows host preflight, then review `lab.cmd up --dry-run`. Use `lab.cmd up` to provision missing guests powered off. |
| Power on and discover | Run `lab.cmd up <vm>...` for the required VM set or tier. Use `lab.cmd check <vm>...` to verify SSH, cloud-init, and privilege readiness. Inspect the fresh inventory with `lab.cmd inventory --format ansible`. |
| Configure and verify | Run `lab.cmd configure <playbook>` through `lab-controller`. Use the target deployment's runbook for the playbook, inventory groups, and extra vars. If a lease changes, recompute the affected service endpoints and source allowlists before bringing dependent services back. Probe from the permitted caller. |
| Power off | Stop or drain services in the deployment's shutdown order, then use `lab.cmd down <vm>...` and confirm power state with `lab.cmd status`. |

See the [worked lab example](../examples/bridged-lab.md) for command order and sample VM declarations.
