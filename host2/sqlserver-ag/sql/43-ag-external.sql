-- step 5, current primary: recreate ag1 as CLUSTER_TYPE = EXTERNAL (Pacemaker decides failover),
-- two synchronous data replicas + sql3 configuration-only (holds AG config, votes, no data).
SET NOCOUNT ON;
BACKUP DATABASE labdb TO DISK = '/var/opt/mssql/data/labdb.bak' WITH INIT, FORMAT;
GO
IF NOT EXISTS (SELECT 1 FROM sys.availability_groups WHERE name = 'ag1')
  CREATE AVAILABILITY GROUP ag1
    WITH (CLUSTER_TYPE = EXTERNAL)
    FOR DATABASE labdb
    REPLICA ON
      N'sql1' WITH (ENDPOINT_URL = N'TCP://sql1:5022', AVAILABILITY_MODE = SYNCHRONOUS_COMMIT,
                    FAILOVER_MODE = EXTERNAL, SEEDING_MODE = AUTOMATIC,
                    SECONDARY_ROLE (ALLOW_CONNECTIONS = ALL)),
      N'sql2' WITH (ENDPOINT_URL = N'TCP://sql2:5022', AVAILABILITY_MODE = SYNCHRONOUS_COMMIT,
                    FAILOVER_MODE = EXTERNAL, SEEDING_MODE = AUTOMATIC,
                    SECONDARY_ROLE (ALLOW_CONNECTIONS = ALL)),
      N'sql3' WITH (ENDPOINT_URL = N'TCP://sql3:5022', AVAILABILITY_MODE = CONFIGURATION_ONLY);
GO
