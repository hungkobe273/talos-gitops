-- step 5, sql3: join as configuration-only replica (no database).
IF NOT EXISTS (SELECT 1 FROM sys.availability_groups WHERE name = 'ag1')
  ALTER AVAILABILITY GROUP ag1 JOIN WITH (CLUSTER_TYPE = EXTERNAL);
GO
