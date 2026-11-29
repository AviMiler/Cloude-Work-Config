---
name: sql-access
description: Read-only look at the project's SQL Server database from Windows PowerShell - list tables and columns, list and read stored procedures, run a SELECT. Use for any task that needs to look at database structure or data. Never changes data.
---

# SQL access (read only)

## Interface
- SQL Server, Windows PowerShell 5.1, `System.Data.SqlClient`. No internet, no installs.
- Use the helper module (import it at the start of every command block):
```powershell
Import-Module "$env:USERPROFILE\.claude\skills\sql-access\scripts\Sql.psm1" -Force
$cs = Get-SqlConnectionString -Path 'appsettings.Development.json'   # add -Name <key> if there are several
Get-SqlTable -ConnectionString $cs -Like '%Order%'
Get-SqlColumn -ConnectionString $cs -Table 'Orders'
Get-SqlProc -ConnectionString $cs -Like '%Order%'
Get-SqlDefinition -ConnectionString $cs -Object 'dbo.GetOrders'
Invoke-SqlRead -ConnectionString $cs -Sql 'SELECT TOP 5 Id, Name FROM dbo.Orders WHERE Id > @id' -Parameters @{ id = 100 }
```
- From Git Bash, run it as `powershell.exe -NoProfile -EncodedCommand ...` (UTF-16LE base64 of the block); inside PowerShell run it directly.

## Connection string
- It is in the `ConnectionStrings` section of the project's `appsettings.Development.json`.
- If that file is not there, or has several entries, ask the user for the path / entry name. Do not guess.
- Never print the connection string, server or database name.

## Read only
- Never write: no INSERT, UPDATE, DELETE, MERGE, DDL, and no EXEC of procedures. Only read data and read procedure source with `Get-SqlDefinition`.
- One SELECT per call, with a narrow `WHERE` and `TOP`. Values go through `-Parameters`, never string concatenation.
- If the user asks for a change, say this skill is read-only and give them the SQL to run themselves.
