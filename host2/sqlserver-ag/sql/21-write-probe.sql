SET NOCOUNT ON;
INSERT labdb.dbo.probe (src) VALUES (@@SERVERNAME);
SELECT COUNT(*) AS rows_total, MAX(id) AS last_id FROM labdb.dbo.probe;
GO
