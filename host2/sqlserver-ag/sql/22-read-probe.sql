SET NOCOUNT ON;
SELECT @@SERVERNAME AS reader, COUNT(*) AS rows_total, MAX(id) AS last_id FROM labdb.dbo.probe;
GO
