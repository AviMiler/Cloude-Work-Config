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

## How to run it
- Claude Code on the work machine usually runs commands through Git Bash. From Git Bash run PowerShell ONLY like this (quoted heredoc, `-EncodedCommand`):
```bash
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -OutputFormat Text -EncodedCommand "$(iconv -f UTF-8 -t UTF-16LE <<'PS' | base64 -w0
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Import-Module "$env:USERPROFILE\.claude\skills\sql-access\scripts\Sql.psm1" -Force
$cs = Get-SqlConnectionString -Path 'appsettings.Development.json'
Get-SqlTable -ConnectionString $cs -Like '%Order%'
PS
)"
```
- The heredoc delimiter MUST be quoted (`'PS'`), otherwise bash expands `$vars` before PowerShell sees them.
- `-ExecutionPolicy Bypass` is required: without it, importing `Sql.psm1` fails with "running scripts is disabled on this system".
- `-OutputFormat Text` keeps errors as plain text (without it, stderr can arrive as CLIXML). `$ProgressPreference = 'SilentlyContinue'` removes the "Preparing modules for first use" progress noise, which otherwise also arrives as CLIXML.
- Never create a .ps1 or any other temporary file, never `powershell -File ...`, and never `$HOME` (in Git Bash it can point to another drive; inside PowerShell use `$env:USERPROFILE`). Run the code directly with the wrapper above.
- Keep one block under about 10,000 characters; split bigger jobs into several calls.
- If the shell is already PowerShell (no bash), run the block directly, without the wrapper.

## Connection string
- This is only a suggestion of where to look: the connection string is usually in the `ConnectionStrings` section of the project's `appsettings.Development.json`. The file is not part of this skill and is not required to exist.
- Before deciding it is missing, search the project folder and its subfolders (the current directory may not be the project folder).
- If you find no file or no usable connection string, STOP and ask the user for the path or the connection string. Do not guess.
- NEVER create or edit `appsettings*.json` or any other settings file, and never write a connection string into any file.
- If it has several entries, `Get-SqlConnectionString` fails with `Several entries, pass -Name: A, B`. Ask the user which entry to use, then run again with `-Name <entry>`. Entry names are not secret and may be shown; the connection string itself must not be.
- Never print the connection string, server or database name.

## Only reading a procedure
- If the task needs only the source of a stored procedure (to read, explain or review it), do not connect to the database. Ask the user for it with the AskUserQuestion tool (a question the user answers inside the session, not a new message): ask for the procedure name and to paste its full text in the answer's free-text ("Other") field.
- Use the pasted text as the procedure source. If the user does not have it, fall back to `Get-SqlDefinition`.

## Read only
- Never write: no INSERT, UPDATE, DELETE, MERGE, DDL, and no EXEC of procedures. Only read data and read procedure source with `Get-SqlDefinition`.
- One SELECT per call, with a narrow `WHERE` and `TOP`. Values go through `-Parameters`, never string concatenation.
- If the user asks for a change, say this skill is read-only and give them the SQL to run themselves.
