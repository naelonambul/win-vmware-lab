# Bridged lab example

This fictional object-storage and query lab uses the documentation subnet `192.0.2.0/24` and a sample assignment block from `192.0.2.70` through `192.0.2.80`. Substitute your own bridged LAN subnet, assigned block, gateway, and DNS before provisioning. Set CPU, memory, and disk sizes for your workload. See [Topology and explicit configuration](../reference/topology.md).

| Guest | Inventory group | Address in this example |
| --- | --- | --- |
| `demo-storage-01` | `storage` | `192.0.2.71/24` |
| `demo-query-01` | `query` | LAN DHCP |

In the example below, storage uses a static address and query uses DHCP. To use DHCP on both guests, remove `ip`, `gateway`, and `dns` from the storage entry as well.

```json
{
  "vms": {
    "demo-storage-01": {
      "image": "ubuntu-24.04",
      "processors": 2,
      "memory_mb": 4096,
      "disk_gb": 40,
      "groups": ["storage"],
      "ip": "192.0.2.71/24",
      "gateway": "192.0.2.1",
      "dns": ["192.0.2.53"]
    },
    "demo-query-01": {
      "image": "ubuntu-24.04",
      "processors": 2,
      "memory_mb": 4096,
      "disk_gb": 30,
      "groups": ["query"]
    }
  }
}
```

## Walkthrough

1. Run the [Windows host preflight](../SKILL.md#2-preflight--bridged-network-first). Review `lab.cmd up --dry-run`, then provision with `lab.cmd up`.
2. Start storage with `lab.cmd up demo-storage-01` and verify guest readiness with `lab.cmd check demo-storage-01`. Apply the storage playbook with `lab.cmd configure` and verify the storage service before starting query.
3. Start query with `lab.cmd up demo-query-01` and run `lab.cmd check demo-query-01`. Use `lab.cmd inventory --format ansible` to inspect the current DHCP address and group membership. Run the query playbook with `lab.cmd configure` and verify that the query service can read an object from storage.
4. For a shutdown test, drain query work and stop the query service before running `lab.cmd down demo-query-01`. Then stop the storage service and run `lab.cmd down demo-storage-01`. Start them again in dependency order, refresh inventory after boot, and repeat the object read.

Use [Ansible and Terraform deployment](../reference/ansible-terraform.md) to adapt this sequence to your playbooks and service readiness checks.
