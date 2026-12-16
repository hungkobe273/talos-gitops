-- step 5, any replica: drop the CLUSTER_TYPE = NONE AG (cluster type cannot be altered).
-- On the primary labdb stays ONLINE; on a secondary it is left RESTORING (see 41).
IF EXISTS (SELECT 1 FROM sys.availability_groups WHERE name = 'ag1')
  DROP AVAILABILITY GROUP ag1;
GO
