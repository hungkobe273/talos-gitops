-- sql1: master key + certificate for endpoint auth, backed up for sql2.
USE master;
IF NOT EXISTS (SELECT 1 FROM sys.symmetric_keys WHERE name = '##MS_DatabaseMasterKey##')
  CREATE MASTER KEY ENCRYPTION BY PASSWORD = '$(MASTER_KEY_PASSWORD)';
IF NOT EXISTS (SELECT 1 FROM sys.certificates WHERE name = 'dbm_certificate')
BEGIN
  CREATE CERTIFICATE dbm_certificate WITH SUBJECT = 'ag1 endpoint', EXPIRY_DATE = '2036-12-31';
  BACKUP CERTIFICATE dbm_certificate TO FILE = '/var/opt/mssql/data/dbm_certificate.cer'
    WITH PRIVATE KEY (FILE = '/var/opt/mssql/data/dbm_certificate.pvk',
                      ENCRYPTION BY PASSWORD = '$(CERT_PASSWORD)');
END
GO
