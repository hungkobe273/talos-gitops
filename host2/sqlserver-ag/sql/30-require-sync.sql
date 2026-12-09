-- old primary: commits wait for one synchronized secondary (no data loss window).
ALTER AVAILABILITY GROUP ag1 SET (REQUIRED_SYNCHRONIZED_SECONDARIES_TO_COMMIT = 1);
GO
