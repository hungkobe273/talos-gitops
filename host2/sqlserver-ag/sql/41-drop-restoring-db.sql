-- step 5, old secondary only: drop the leftover RESTORING copy so automatic seeding can recreate it.
-- Guarded: never drops an ONLINE labdb.
IF EXISTS (SELECT 1 FROM sys.databases WHERE name = 'labdb' AND state_desc = 'RESTORING')
  DROP DATABASE labdb;
SELECT name, state_desc FROM sys.databases WHERE name = 'labdb';
GO
