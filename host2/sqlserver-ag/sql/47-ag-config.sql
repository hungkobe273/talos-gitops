-- read-only: AG definition (cluster type, replica modes) as seen from this replica.
SET NOCOUNT ON;
SELECT ag.name, ag.cluster_type_desc, ag.required_synchronized_secondaries_to_commit AS req_sync,
       ar.replica_server_name, ar.availability_mode_desc, ar.failover_mode_desc
FROM sys.availability_groups ag JOIN sys.availability_replicas ar ON ar.group_id = ag.group_id;
GO
