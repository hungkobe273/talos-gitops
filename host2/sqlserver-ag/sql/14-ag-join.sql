-- sql2: join ag1 and allow automatic seeding to create labdb.
IF NOT EXISTS (SELECT 1 FROM sys.availability_groups WHERE name = 'ag1')
  ALTER AVAILABILITY GROUP ag1 JOIN WITH (CLUSTER_TYPE = NONE);
ALTER AVAILABILITY GROUP ag1 GRANT CREATE ANY DATABASE;
GO
