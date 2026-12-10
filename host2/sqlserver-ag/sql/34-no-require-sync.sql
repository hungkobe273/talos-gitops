-- new primary when the old one is down: do not wait for a synchronized secondary.
ALTER AVAILABILITY GROUP ag1 SET (REQUIRED_SYNCHRONIZED_SECONDARIES_TO_COMMIT = 0);
GO
