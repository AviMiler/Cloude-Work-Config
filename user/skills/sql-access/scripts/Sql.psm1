# Sql.psm1: small READ-ONLY helper for SQL Server (System.Data.SqlClient, Windows PowerShell 5.1).
# No write functions exist. Every query runs inside a transaction that is always rolled back.

function Get-SqlConnectionString {
    # Reads one connection string from the ConnectionStrings section of an appsettings file.
    param(
        [string]$Path = 'appsettings.Development.json',
        [string]$Name
    )
    if (-not (Test-Path -LiteralPath $Path)) { throw "Settings file not found: $Path. Do NOT create it: search the project subfolders, then ask the user for the path or the connection string" }
    $json = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    $entries = @($json.ConnectionStrings.PSObject.'Properties')
    if ($entries.Count -eq 0) { throw "No ConnectionStrings section in $Path" }
    if (-not $Name) {
        if ($entries.Count -gt 1) { throw "Several entries, pass -Name: $($entries.'Name' -join ', ')" }
        return [string]$entries[0].Value
    }
    $hit = $entries | Where-Object { $_.'Name' -eq $Name }
    if (-not $hit) { throw "Entry '$Name' not found. Entries: $($entries.'Name' -join ', ')" }
    return [string]$hit.Value
}

function Invoke-SqlRead {
    # Runs ONE SELECT/WITH statement. Parameters: @{ id = 5 } used as @id.
    param(
        [Parameter(Mandatory)][string]$ConnectionString,
        [Parameter(Mandatory)][string]$Sql,
        [hashtable]$Parameters = @{},
        [int]$Top = 50
    )
    if ($Sql -notmatch '^\s*(SELECT|WITH)\b') { throw 'Read-only: only SELECT or WITH statements are allowed.' }
    if ($Sql -match '(?i)\b(INSERT|UPDATE|DELETE|MERGE|DROP|ALTER|CREATE|TRUNCATE|EXEC|EXECUTE|GRANT|INTO)\b|;\s*\S') {
        throw 'Read-only: the statement contains a forbidden keyword or more than one statement.'
    }
    $conn = New-Object System.Data.SqlClient.SqlConnection $ConnectionString
    try {
        $conn.'Open'()
        $tran = $conn.BeginTransaction()
        $cmd = $conn.CreateCommand()
        $cmd.Transaction = $tran
        $cmd.CommandText = $Sql
        $cmd.CommandTimeout = 30
        foreach ($k in $Parameters.Keys) { [void]$cmd.Parameters.AddWithValue("@$k", $Parameters[$k]) }
        $table = New-Object System.Data.DataTable
        $reader = $cmd.ExecuteReader()
        $count = 0
        $table.Load($reader)
        $reader.Close()
        $tran.Rollback()
        $table.Rows | Select-Object -First $Top | ForEach-Object { $_ }
        if ($table.Rows.Count -gt $Top) { Write-Warning "Showing $Top of $($table.Rows.Count) rows. Narrow the query." }
    }
    finally { $conn.Close() }
}

function Get-SqlTable {
    param([Parameter(Mandatory)][string]$ConnectionString, [string]$Like = '%')
    Invoke-SqlRead -ConnectionString $ConnectionString -Parameters @{ like = $Like } -Top 200 -Sql @'
SELECT s.[name] AS [Schema], t.[name] AS [Table]
FROM sys.tables t JOIN sys.schemas s ON s.schema_id = t.schema_id
WHERE t.[name] LIKE @like
ORDER BY s.[name], t.[name]
'@
}

function Get-SqlColumn {
    param([Parameter(Mandatory)][string]$ConnectionString, [Parameter(Mandatory)][string]$Table)
    Invoke-SqlRead -ConnectionString $ConnectionString -Parameters @{ t = $Table } -Top 200 -Sql @'
SELECT s.[name] AS [Schema], o.[name] AS [Table], c.[name] AS [Column], ty.[name] AS [Type],
       c.max_length AS MaxLength, c.is_nullable AS Nullable
FROM sys.columns c
JOIN sys.objects o ON o.object_id = c.object_id AND o.type IN ('U','V')
JOIN sys.schemas s ON s.schema_id = o.schema_id
JOIN sys.types ty ON ty.user_type_id = c.user_type_id
WHERE o.[name] = @t
ORDER BY o.[name], c.column_id
'@
}

function Get-SqlProc {
    param([Parameter(Mandatory)][string]$ConnectionString, [string]$Like = '%')
    Invoke-SqlRead -ConnectionString $ConnectionString -Parameters @{ like = $Like } -Top 200 -Sql @'
SELECT s.[name] AS [Schema], p.[name] AS [Procedure]
FROM sys.procedures p JOIN sys.schemas s ON s.schema_id = p.schema_id
WHERE p.[name] LIKE @like
ORDER BY s.[name], p.[name]
'@
}

function Get-SqlDefinition {
    # Source text of a procedure, view or function.
    param([Parameter(Mandatory)][string]$ConnectionString, [Parameter(Mandatory)][string]$Object)
    Invoke-SqlRead -ConnectionString $ConnectionString -Parameters @{ o = $Object } -Top 1 -Sql @'
SELECT OBJECT_DEFINITION(OBJECT_ID(@o)) AS Definition
'@ | ForEach-Object { $_.Definition }
}

Export-ModuleMember -Function Get-SqlConnectionString, Invoke-SqlRead, Get-SqlTable, Get-SqlColumn, Get-SqlProc, Get-SqlDefinition
