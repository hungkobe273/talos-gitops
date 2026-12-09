-- both: mirroring endpoint on 5022, certificate auth.
IF NOT EXISTS (SELECT 1 FROM sys.database_mirroring_endpoints WHERE name = 'hadr_endpoint')
  CREATE ENDPOINT hadr_endpoint AS TCP (LISTENER_PORT = 5022)
    FOR DATABASE_MIRRORING (ROLE = ALL, AUTHENTICATION = CERTIFICATE dbm_certificate,
                            ENCRYPTION = REQUIRED ALGORITHM AES);
ALTER ENDPOINT hadr_endpoint STATE = STARTED;
IF NOT EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = 'AlwaysOn_health')
  PRINT 'no AlwaysOn_health session';
ELSE
  ALTER EVENT SESSION AlwaysOn_health ON SERVER WITH (STARTUP_STATE = ON);
GO
