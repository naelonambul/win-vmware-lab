# Topology and explicit configuration

## Inventory and placement

Make the data path and management path visible in one role map. For each environment, record the following where relevant.

| Area | Record and check |
| --- | --- |
| Deployment | Controller or submit gateway, execution account, rollout scope, and which config owns the deployment |
| Placement | Hostname, role groups, VM or container, physical host and disk, CPU, RAM, data/log/scratch mounts |
| Connectivity | Bind and advertised endpoints, clients and ports, address source, resolver, firewall rules, SSH identity |
| Capacity | Service JVM heaps, worker allocation, driver and executor overhead, local spill and log space |
| Persistence | Queue offsets, HDFS metadata and blocks or object bucket, catalog DB, checkpoints, event logs, backup ownership |
| Recovery | Quorum placement, expected healthy members, dependencies, client failover, and state to preserve |

A gateway may share an existing management node. Coordination, storage masters, workers, metadata DB, catalog, query, and history roles may share machines if resource usage and failure effects are understood. A pair of service processes on one host can prove process failover. Physical host or disk loss requires independent placement. Apply rack awareness to real failure domains.

## Windows host memory

Run this read-only snapshot on each Windows host before powering on a VM batch and again after its services are ready.

```powershell
$os = Get-CimInstance Win32_OperatingSystem
$memory = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory
$modules = Get-CimInstance Win32_PhysicalMemory
$pagefiles = Get-CimInstance Win32_PageFileUsage
$vmware = Get-Process vmware-vmx -ErrorAction SilentlyContinue

[pscustomobject]@{
    InstalledGiB = [math]::Round(($modules | Measure-Object Capacity -Sum).Sum / 1GB, 2)
    WindowsVisibleGiB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    UsedPhysicalGiB = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 2)
    AvailablePhysicalGiB = [math]::Round($memory.AvailableBytes / 1GB, 2)
    VMwareWorkingSetGiB = [math]::Round(($vmware | Measure-Object WorkingSet64 -Sum).Sum / 1GB, 2)
    CommittedGiB = [math]::Round($memory.CommittedBytes / 1GB, 2)
    CommitLimitGiB = [math]::Round($memory.CommitLimit / 1GB, 2)
    PageFileUsedMiB = ($pagefiles | Measure-Object CurrentUsage -Sum).Sum
    PagesInputPerSecond = $memory.PagesInputPersec
}
```

Use `lab.cmd status` to identify running guests and sum the configured `memory_mb` for guests about to start. Compare their demand with current available physical memory, leaving headroom for Windows, VMware overhead, and workload growth. VMware working sets are already part of host use. Commit limits include pagefile capacity. Sample page-in rates across the workload before concluding that there is sustained memory pressure.

If the full workload set exceeds available capacity, boot and validate dependency groups in batches. Keep live prerequisites up while testing their consumers. Record which groups ran together and recheck host memory before starting the next tier.

## Names and addresses

- Identify the subnet and prefix of the physical LAN attached to the selected VMware bridge. Confirm the gateway and DNS with the network owner when static addressing is used.
- For static guests, use the assigned address block for that environment. Validate that each address is usable, within that subnet and block, and free of conflicts across VMware hosts. Keep manually assigned addresses outside the dynamic DHCP pool or reserve them with the DHCP administrator.
- For LAN DHCP, omit `ip` and discover the current address after boot. If a specific allocation block or stable lease is required, have the network owner configure it on the DHCP server.
- Choose short, unique, role-based hostnames such as `<environment>-<role>-<index>` when environments share a network. Keep the aliases stable across IP changes. Use inventory groups to target roles independently of hostname spelling.

See the [worked lab example](../examples/bridged-lab.md) for a fictional subnet, allocation block, and role names.

- VMware can take stable hostnames and Ansible roles from VM declarations, with cloud-init applying hostnames. Use discovered, current addresses for DHCP guests. Use an approved reservation or managed DNS alias when a durable endpoint is needed. Keep SSH host-key verification tied to guest identity.
- Use Compose service names inside Compose networks. Keep advertised addresses reachable from the actual consumers. Use the intended bind address and access rules for any management or service port that crosses a network boundary.
- When there is no usable DNS and guests need name resolution, generate a managed `/etc/hosts` block from the current inventory. Validate duplicate names or addresses and preserve unrelated entries. Avoid copying a second hand-maintained IP table around the cluster.
- Recheck addresses after a restart. If they changed, reconcile settings that embed IPs, including advertised URLs, service bind addresses, firewall allowlists, and client configuration. Prove connectivity from the dependent peer. A successful controller SSH check covers only the management path.

## Explicit service configuration

- Set runtime and config paths such as `JAVA_HOME`, `HADOOP_CONF_DIR`, `SPARK_HOME`, and the Python executable in the service unit, container, or job wrapper. Service managers do not generally inherit an operator's login shell.
- Use a shared template for common settings and explicit per-role values for node IDs, listeners, storage locations, and resource limits. Run daemons under their service account where supported. Keep credentials in the deployment's existing protected store.
- For native daemons under systemd, choose foreground mode where supported so systemd can track process health. Record the service's restart behavior and verify the listener and a real client query.
- Compare daemon, worker, and workload limits before changing scheduler settings. Include Python workers, JVM overhead, and space for local shuffle or spill. Measure before adding dynamic allocation or an external shuffle service.
