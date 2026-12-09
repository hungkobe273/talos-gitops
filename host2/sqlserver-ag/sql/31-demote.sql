-- old primary: step down to secondary (planned failover, CLUSTER_TYPE = NONE).
ALTER AVAILABILITY GROUP ag1 SET (ROLE = SECONDARY);
GO
