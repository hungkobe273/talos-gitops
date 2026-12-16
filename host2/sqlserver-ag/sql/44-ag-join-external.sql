-- step 5, data secondary: join the EXTERNAL AG, let automatic seeding create labdb.
IF NOT EXISTS (SELECT 1 FROM sys.availability_groups WHERE name = 'ag1')
  ALTER AVAILABILITY GROUP ag1 JOIN WITH (CLUSTER_TYPE = EXTERNAL);
ALTER AVAILABILITY GROUP ag1 GRANT CREATE ANY DATABASE;
GO
