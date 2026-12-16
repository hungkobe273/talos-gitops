-- step 5, all replicas after join: rights the ocf:mssql:ag agent needs on ag1.
GRANT ALTER, CONTROL, VIEW DEFINITION ON AVAILABILITY GROUP::ag1 TO pacemakerLogin;
GO
