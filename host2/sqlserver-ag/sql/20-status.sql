-- read-only: role and sync state as seen from this replica.
SET NOCOUNT ON;
SELECT @@SERVERNAME AS server, ar.replica_server_name AS replica, rs.role_desc,
       rs.connected_state_desc, rs.synchronization_health_desc
FROM sys.dm_hadr_availability_replica_states rs
JOIN sys.availability_replicas ar ON ar.replica_id = rs.replica_id;
SELECT @@SERVERNAME AS server, DB_NAME(database_id) AS db, is_local, synchronization_state_desc,
       log_send_queue_size, redo_queue_size
FROM sys.dm_hadr_database_replica_states;
GO
