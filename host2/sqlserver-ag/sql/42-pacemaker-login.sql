-- step 5, all replicas: login used by the ocf:mssql:ag agent (password also in /var/opt/mssql/secrets/passwd).
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = 'pacemakerLogin')
  CREATE LOGIN pacemakerLogin WITH PASSWORD = '$(PACEMAKER_PASSWORD)';
ELSE
  ALTER LOGIN pacemakerLogin WITH PASSWORD = '$(PACEMAKER_PASSWORD)';
GRANT VIEW SERVER STATE TO pacemakerLogin;
GO
