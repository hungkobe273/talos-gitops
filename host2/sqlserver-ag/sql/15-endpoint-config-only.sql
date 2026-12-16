-- sql3 (Express, configuration-only replica): same endpoint as 12-endpoint.sql.
-- Express may refuse ROLE = ALL (it can only be a witness for mirroring); fall back to WITNESS.
IF NOT EXISTS (SELECT 1 FROM sys.database_mirroring_endpoints WHERE name = 'hadr_endpoint')
BEGIN
  BEGIN TRY
    EXEC('CREATE ENDPOINT hadr_endpoint AS TCP (LISTENER_PORT = 5022)
            FOR DATABASE_MIRRORING (ROLE = ALL, AUTHENTICATION = CERTIFICATE dbm_certificate,
                                    ENCRYPTION = REQUIRED ALGORITHM AES);');
    PRINT 'endpoint ROLE = ALL';
  END TRY
  BEGIN CATCH
    PRINT 'ROLE = ALL refused: ' + ERROR_MESSAGE();
    EXEC('CREATE ENDPOINT hadr_endpoint AS TCP (LISTENER_PORT = 5022)
            FOR DATABASE_MIRRORING (ROLE = WITNESS, AUTHENTICATION = CERTIFICATE dbm_certificate,
                                    ENCRYPTION = REQUIRED ALGORITHM AES);');
    PRINT 'endpoint ROLE = WITNESS';
  END CATCH
END
ALTER ENDPOINT hadr_endpoint STATE = STARTED;
GO
