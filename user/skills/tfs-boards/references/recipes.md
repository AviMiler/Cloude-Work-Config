# tfs-boards recipes

Run each from the tfs-core PowerShell wrapper, first line = the `Import-Module` of Boards.psm1 (SKILL.md). Rules: tfs-core rules 2-6 and 11.

## 1. My open items -> email (sends a mail)
One call does everything: read my open items, build the body, send it. Do not split it into one tool call per step, do not write temp files, and do not hand-write WIQL (`Get-TfsMyItems` already does it).
```bash
powershell.exe -NoProfile -NonInteractive -OutputFormat Text -ExecutionPolicy Bypass -EncodedCommand "$(iconv -f UTF-8 -t UTF-16LE <<'PS' | base64 -w0
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Import-Module "$env:USERPROFILE\.claude\skills\tfs-boards\scripts\Boards.psm1" -Force
$items = @(Get-TfsMyItems -Top 200)
if ($items.Count -eq 0) {
    'no open items'
} else {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("המשימות הפתוחות שלי ($($items.Count))")
    foreach ($g in ($items | Group-Object Type)) {
        $lines.Add('')
        $lines.Add("$($g.'Name') ($($g.Count))")
        foreach ($i in $g.Group) { $lines.Add("[$($i.Id)] $($i.Title) ($($i.State))") }
    }
    $body = $lines -join "`r`n"
    $send = "$env:USERPROFILE\.claude\skills\outlook-access\scripts\send-mail.ps1"
    $global:LASTEXITCODE = 0
    $res = & $send -Subject 'המשימות הפתוחות שלי ב-TFS' -Body $body 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { "send failed: $($res.Trim())" } else { $res.Trim() }
    if ($items.Count -ge 200) { 'warning: the list was cut at the cap (200); more open items may exist' }
}
PS
)"
```
- Sending mail is a write: only when the user asked for the mail. If the send script is missing, say so; do not improvise another way.

## 2. Specification to work items (WRITE)
Method in boards.md section 13. Order: read the spec, discover types and fields, show the proposed tree and wait for approval, `New-TfsItem` dry run for one item per type, then `-Commit` parents first (keep ids in `$map`), then children with `-ParentId`, verify and print a table (ID, type, title, parent).
- Create ONE item, show it, ask "continue with the rest?" before the batch.
- On any error: stop, list what exists, ask. Never retry blindly (duplicates).

## 3. Bulk update work items (WRITE)
1. Build the id list with WIQL. Show count and the first 10 titles.
2. Show the exact change (field, old to new).
3. Dry run `Set-TfsItem` (no `-Commit`) on ONE item. Show the result.
4. After approval, apply to the rest in a loop with a short pause (`Start-Sleep -Milliseconds 300`). Collect id, ok/failed, error per item.
5. Print the summary table. Never exceed the approved list. This needs the second confirmation of tfs-core rule 3.

## 4. Export work items to CSV
```powershell
$rows = (Invoke-Tfs "_apis/wit/workitemsbatch" -Method POST -Body @{ ids = @($ids); fields = @("System.Title","System.WorkItemType","System.State") }).value |
  ForEach-Object { [pscustomobject]@{ Id=$_.'id'; Type=$_.fields.'System.WorkItemType'; Title=$_.fields.'System.Title'; State=$_.fields.'System.State' } }
$rows | Export-Csv -Path "C:\temp\items.csv" -NoTypeInformation -Encoding UTF8
```
- UTF8 keeps Hebrew readable in Excel. Batches are limited to 200 ids: split with a loop for more.
- Save only where the user said (tfs-core rule on files). Do not export sensitive fields unless asked.

## 5. Sprint status
1. Current iteration (boards.md section 11): `$timeframe=current`.
2. Items in it: `.../iterations/<id>/workitems` (version `6.0-preview.1`), then batch fetch fields.
3. Count by state (`Group-Object State`) and by assignee only if asked.
4. Report: total, done, in progress, not started, blocked (by tag or state if the process has one).
