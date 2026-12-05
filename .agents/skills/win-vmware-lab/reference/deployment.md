# Deployment and validation

## Deploy in dependency order

Build the order from the chosen products and pinned versions. Record a readiness gate and a recovery condition for each layer.

| Layer | Deployment and acceptance |
| --- | --- |
| Hosts and artifacts | Confirm bridge or service network, SSH identity, address resolution, clock, storage mounts, and resource headroom. Pin and verify release artifacts. Check planned changes before creating or replacing anything. |
| Coordination | If required, assign consistent peer membership and unique server IDs. Start enough members to form a quorum and verify the leader and peers. A standalone deployment may omit this layer. |
| Durable storage | For HDFS HA, prepare journal quorum, initialize the namespace once, bootstrap the standby from existing state, then verify automatic failover and usable replicas. Verify the selected fencing mechanism. For object storage, check an authenticated bucket write and read from a real consumer. |
| Broker and ingestion | Verify the topic or stream, membership and replication where applicable, producer acknowledgements and consumer offsets. Verify sample records in the storage sink. Preserve consumer group and replay state. |
| Compute | Verify resource-manager readiness and registered workers. Run an actual distributed task and confirm the driver and workers use the expected runtime and can access storage. Test fixed sizing before optimizing allocation. |
| Metadata DB and catalog | Initialize the database and apply supported migrations with the catalog's scoped credentials. Configure the chosen catalog and verify a table write, catalog lookup, and fresh-session read. Apply the same checks to an existing REST catalog or Hive Metastore. |
| Query and batch | Configure the actual consumer connector, catalog URI, and identity. Run a query that reads stored data through the catalog. For ML or downstream batch, pin the input snapshot when available and verify artifact readback. |

For guarded operations such as NameNode format, ZooKeeper HA initialization, or metadata schema initialization, check the product's existing state and cluster identity first. Distinguish initial creation, upgrade/migration, and routine restart. Use the live status and version-specific documented procedure when recovering existing state.

## Acceptance and recovery

- Prefer readiness checks that inspect the service itself. For HDFS and YARN examples, use `hdfs dfsadmin -report` and `yarn node -list`. For a configured HA pair, use `hdfs haadmin -getAllServiceState` or `yarn rmadmin -getAllServiceState` and confirm a client can continue after failover.
- Use a uniquely identifiable fixture. Compare IDs and counts across published, stored, and queried results. Verify checkpoint resume and replay without duplicating those IDs. A direct table seed tests downstream jobs and leaves broker and connector delivery untested.
- Before a rollout, record or preserve the relevant catalog state, offsets, checkpoints, filesystem identity, and previous service artifacts. Define which client traffic stops before the rollback and which dependencies stay healthy during it.
- Test one failure at a time, check actual recovery, and restore expected membership afterward. Treat worker loss, control-plane loss, and physical-host loss as different scenarios.
- Preserve logs and a concise test record. Report what ran on the real topology, any test-only adaptation, and which boundaries still lack evidence.

## Spark on YARN

- Add `spark.eventLog.enabled` and a durable `spark.eventLog.dir` for completed-job diagnostics. Point the History Server at the same directory with `spark.history.fs.logDirectory`. Use access controls and retention appropriate to the cluster. YARN log aggregation still supplies container stdout and stderr.
- Consider a versioned `spark.yarn.archive` on HDFS for repeated Spark submissions. Build it from the matching distribution and verify client access. Keep separate job dependency resolution and a rollback path for the previous archive.
- Treat dynamic allocation as a tuning change. Check the exact Spark release's shuffle retention options and worker compatibility, cap executors against capacity, and compare against a fixed-executor baseline.
- For HA, validate real failure domains and fencing. An example that returns success from a fencing command does not demonstrate that a stale primary was isolated.

## Verification for common platform layouts

- For Spark on YARN with HDFS, run a distributed job and verify the Python interpreter on the workers, checkpoint recovery, and event reconciliation.
- For a platform with a remote compute endpoint, object storage, and a catalog, verify the catalog and bucket from the consuming job, then check snapshot handoff and downstream artifact readback.
- In a bridged DHCP deployment, regenerate inventory after lease changes. Reconcile service endpoints and firewall allowlists together before starting consumers.
