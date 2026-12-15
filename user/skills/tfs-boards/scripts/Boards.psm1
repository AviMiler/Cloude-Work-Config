# Boards.psm1: Azure DevOps Server (TFS 2020) work items for Windows PowerShell 5.1: my items, one item, item tree, create and update (dry run unless -Commit). Uses Invoke-Tfs from the tfs-core skill.

$script:TfsModule = Join-Path (Join-Path (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'tfs-core') 'scripts') 'Tfs.psm1'
if (-not (Get-Command Invoke-Tfs -ErrorAction SilentlyContinue)) {
    if (-not (Test-Path -LiteralPath $script:TfsModule)) { throw 'Boards.psm1 needs the tfs-core skill next to it (skills\tfs-core\scripts\Tfs.psm1)' }
    Import-Module $script:TfsModule -Global
}

#region Work items

function Get-TfsBatch {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][int[]]$Ids,
        [Parameter(Mandatory)][string[]]$Fields
    )

    # workitemsbatch accepts at most 200 ids per call; the answer is unordered, so restore the input order.
    $byId = @{}
    for ($i = 0; $i -lt $Ids.Count; $i += 200) {
        $last = [Math]::Min($i + 199, $Ids.Count - 1)
        $resp = Invoke-Tfs -Path '_apis/wit/workitemsbatch' -Method POST -Body @{ ids = @($Ids[$i..$last]); fields = $Fields }
        foreach ($wi in $resp.value) { $byId[[int]$wi.'id'] = $wi }
    }
    foreach ($id in $Ids) {
        if ($byId.ContainsKey($id)) { $byId[$id] }
    }
}

function ConvertTo-TfsFieldValue {
    [CmdletBinding()]
    [OutputType([object], [string])]
    param($Value)

    if ($Value -is [pscustomobject] -and $Value.PSObject.'Properties'['displayName']) { return [string]$Value.displayName }
    return $Value
}

function ConvertTo-TfsRelation {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)]$Relation)

    # Only the kind and the target id are kept; the URL itself contains the server name.
    $url = [string]$Relation.url
    $kind = 'Other'
    $targetId = $null
    if ($Relation.rel -eq 'Hyperlink') { $kind = 'Hyperlink' }
    elseif ($url -match '(?i)/_apis/wit/workitems/(\d+)$') {
        $kind = 'WorkItem'
        $targetId = [int]$Matches[1]
    }
    elseif ($url -match '^vstfs:///([^/]+/[^/]+)/(.+)$') {
        $kind = $Matches[1]
        $targetId = ($Matches[2] -split '(?i)%2f|/')[-1]
    }
    $name = ''
    if ($Relation.PSObject.'Properties'['attributes'] -and $Relation.attributes.PSObject.'Properties'['name']) { $name = [string]$Relation.attributes.'name' }
    return [pscustomobject][ordered]@{ Rel = [string]$Relation.rel; TargetId = $targetId; Target = $kind; Name = $name }
}

<#
.SYNOPSIS
Lists my open work items (assigned to me, not in a closed state): Id, Type, State, Title.
.PARAMETER Top
Maximum items; 0 means the configured DefaultTop, larger than MaxTop is capped with a warning.
.EXAMPLE
Get-TfsMyItems -Top 10
#>
function Get-TfsMyItems {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([int]$Top = 0)

    Assert-TfsConfig
    $ctx = Get-TfsContext
    $n = Get-TfsTop -Top $Top
    $states = ((Get-TfsSetting -Name 'ClosedStates') | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ','
    $query = 'SELECT [' + $ctx.FieldId + '] FROM WorkItems WHERE [System.TeamProject] = @project AND [System.AssignedTo] = @Me AND [System.State] NOT IN (' + $states + ') ORDER BY [System.ChangedDate] DESC'
    $resp = Invoke-Tfs -Path ($ctx.Proj + '/_apis/wit/wiql?$top=' + $n) -Method POST -Body @{ query = $query }
    $ids = New-Object System.Collections.Generic.List[int]
    foreach ($w in $resp.workItems) { $ids.Add([int]$w.'id') }
    if ($ids.Count -eq 0) { return }
    $fields = @($ctx.FieldId, 'System.WorkItemType', 'System.State', 'System.Title')
    foreach ($wi in (Get-TfsBatch -Ids $ids.ToArray() -Fields $fields)) {
        [pscustomobject][ordered]@{
            Id    = [int]$wi.'id'
            Type  = $wi.fields.'System.WorkItemType'
            State = $wi.fields.'System.State'
            Title = $wi.fields.'System.Title'
        }
    }
}

<#
.SYNOPSIS
Reads one work item: Id, Type, State, Title, AreaPath, IterationPath, Tags, Changed, Rev (plus -Fields; with -Links also Relations).
.PARAMETER Fields
Extra field reference names to include; identity values are returned as display names.
.PARAMETER Links
Adds Relations (Rel, TargetId, Target, Name). Uses $expand=relations, which cannot be combined with fields=, so all fields are fetched.
.EXAMPLE
Get-TfsItem -Id 1234 -Links
#>
function Get-TfsItem {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][int]$Id,
        [switch]$Links,
        [string[]]$Fields
    )

    Assert-TfsConfig
    if ($Links) {
        $path = '_apis/wit/workitems/' + $Id + '?$expand=relations'
    }
    else {
        $names = @('System.WorkItemType', 'System.State', 'System.Title', 'System.AreaPath', 'System.IterationPath', 'System.Tags', 'System.ChangedDate', 'System.Rev') + @($Fields | Where-Object { $_ })
        $path = '_apis/wit/workitems/' + $Id + '?fields=' + (($names | Select-Object -Unique | ForEach-Object { [uri]::EscapeDataString($_) }) -join ',')
    }
    $wi = Invoke-Tfs -Path $path
    $f = $wi.fields
    $out = [ordered]@{
        Id            = [int]$wi.'id'
        Type          = $f.'System.WorkItemType'
        State         = $f.'System.State'
        Title         = $f.'System.Title'
        AreaPath      = $f.'System.AreaPath'
        IterationPath = $f.'System.IterationPath'
        Tags          = $f.'System.Tags'
        Changed       = Format-TfsDate -Value $f.'System.ChangedDate'
        Rev           = $wi.rev
    }
    foreach ($name in $Fields) {
        if ($name) { $out[$name] = ConvertTo-TfsFieldValue -Value $f.$name }
    }
    if ($Links) {
        $rels = New-Object System.Collections.Generic.List[object]
        foreach ($r in $wi.relations) { $rels.Add((ConvertTo-TfsRelation -Relation $r)) }
        $out.Relations = $rels.ToArray()
    }
    [pscustomobject]$out
}

#endregion Work items

#region Work item writes

function Invoke-TfsPatch {
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateSet('POST', 'PATCH')][string]$Method,
        [Parameter(Mandatory)][System.Collections.Generic.List[object]]$Ops
    )

    # The ops go out as a real array (ToArray) so a single operation is still a JSON array.
    return Invoke-Tfs -Path $Path -Method $Method -Body $Ops.ToArray() -ContentType 'application/json-patch+json'
}

<#
.SYNOPSIS
Creates a work item. Dry run by default (validateOnly, nothing saved); -Commit really creates it and returns what was stored.
.DESCRIPTION
Fields are given by reference name (for example Microsoft.VSTS.Common.Priority). -ParentId links the new item to its parent. With -Commit the item is created only if ShouldProcess agrees (so -WhatIf still only validates). The safety protocol in the skill file (show the plan, wait for approval) still applies; this function cannot enforce it.
.EXAMPLE
New-TfsItem -Type Task -Title 'Write tests' -ParentId 1234
.EXAMPLE
New-TfsItem -Type Task -Title 'Write tests' -ParentId 1234 -Commit
#>
function New-TfsItem {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Low')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Type,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Title,
        [hashtable]$Fields,
        [int]$ParentId,
        [switch]$Commit
    )

    Assert-TfsConfig
    $ctx = Get-TfsContext
    $hasParent = $PSBoundParameters.ContainsKey('ParentId')
    $ops = New-Object System.Collections.Generic.List[object]
    $changes = New-Object System.Collections.Generic.List[object]
    $names = New-Object System.Collections.Generic.List[string]
    $ops.Add([ordered]@{ op = 'add'; path = '/fields/System.Title'; value = $Title })
    $changes.Add([pscustomobject][ordered]@{ Field = 'System.Title'; Old = $null; New = $Title })
    $names.Add('System.Title')
    if ($Fields) {
        foreach ($key in ($Fields.Keys | Sort-Object)) {
            if ($key -eq 'System.Title') { throw '-Fields must not contain System.Title; use -Title' }
            if ($null -eq $Fields[$key]) { throw "Field $key has no value; a null value is only meaningful in Set-TfsItem" }
            $ops.Add([ordered]@{ op = 'add'; path = '/fields/' + $key; value = $Fields[$key] })
            $changes.Add([pscustomobject][ordered]@{ Field = $key; Old = $null; New = $Fields[$key] })
            $names.Add([string]$key)
        }
    }
    if ($hasParent) {
        $parentUrl = $ctx.Base + '/_apis/wit/workItems/' + $ParentId
        $ops.Add([ordered]@{ op = 'add'; path = '/relations/-'; value = [ordered]@{ rel = 'System.LinkTypes.Hierarchy-Reverse'; url = $parentUrl } })
    }
    $createPath = $ctx.Proj + '/_apis/wit/workitems/$' + [uri]::EscapeDataString($Type)
    $null = Invoke-TfsPatch -Path ($createPath + '?validateOnly=true') -Method POST -Ops $ops

    $parentOut = $null
    if ($hasParent) { $parentOut = $ParentId }
    if (-not ($Commit -and $PSCmdlet.ShouldProcess("new $Type", 'Create work item'))) {
        $note = 'Nothing saved. Re-run with -Commit to create the item.'
        if ($Commit) { $note = 'WhatIf: nothing saved (the write was not confirmed).' }
        return [pscustomobject][ordered]@{
            Mode      = 'DryRun'
            Action    = 'Create'
            Target    = "new $Type"
            ParentId  = $parentOut
            Changes   = $changes.ToArray()
            Validated = $true
            Note      = $note
        }
    }
    $created = Invoke-TfsPatch -Path $createPath -Method POST -Ops $ops
    $id = [int]$created.'id'
    if ($hasParent) { $stored = Get-TfsItem -Id $id -Fields $names.ToArray() -Links }
    else { $stored = Get-TfsItem -Id $id -Fields $names.ToArray() }
    $storedFields = [ordered]@{}
    foreach ($name in $names) { $storedFields[$name] = $stored.PSObject.'Properties'[$name].Value }
    $storedParent = $null
    foreach ($rel in $stored.Relations) {
        if ($rel.Rel -eq 'System.LinkTypes.Hierarchy-Reverse') { $storedParent = $rel.TargetId }
    }
    [pscustomobject][ordered]@{
        Mode     = 'Committed'
        Id       = $id
        Type     = $stored.Type
        State    = $stored.State
        Title    = $stored.Title
        Stored   = [pscustomobject]$storedFields
        ParentId = $storedParent
    }
}

<#
.SYNOPSIS
Changes one work item. Dry run by default (shows old and new values, validateOnly); -Commit applies it and returns the stored values with a per-field Match.
.DESCRIPTION
-Fields maps reference names to new values; a $null value removes the field. -AddTag merges tags into the current ones. System.Tags in -Fields replaces the whole tag string. -ExpectedRev adds a test of the revision so a concurrent edit is rejected. One item per call. The safety protocol in the skill file (show the plan, wait for approval) still applies.
.EXAMPLE
Set-TfsItem -Id 1234 -Fields @{ 'System.State' = 'Active' }
.EXAMPLE
Set-TfsItem -Id 1234 -AddTag 'reviewed' -Commit
#>
function Set-TfsItem {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Low')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][int]$Id,
        [hashtable]$Fields,
        [string[]]$AddTag,
        [int]$ExpectedRev,
        [switch]$Commit
    )

    Assert-TfsConfig
    $keys = New-Object System.Collections.Generic.List[string]
    if ($Fields) { foreach ($key in ($Fields.Keys | Sort-Object)) { $keys.Add([string]$key) } }
    if ($keys.Count -eq 0 -and -not $AddTag) { throw 'Nothing to change: give -Fields or -AddTag' }
    if ($AddTag -and $keys -contains 'System.Tags') { throw 'Use either -AddTag or System.Tags in -Fields, not both' }
    $readNames = New-Object System.Collections.Generic.List[string]
    $readNames.AddRange($keys)
    if ($AddTag) { $readNames.Add('System.Tags') }
    $current = Get-TfsItem -Id $Id -Fields $readNames.ToArray()

    $ops = New-Object System.Collections.Generic.List[object]
    $changes = New-Object System.Collections.Generic.List[object]
    if ($PSBoundParameters.ContainsKey('ExpectedRev')) { $ops.Add([ordered]@{ op = 'test'; path = '/rev'; value = $ExpectedRev }) }
    foreach ($key in $keys) {
        $new = $Fields[$key]
        if ($null -eq $new) { $ops.Add([ordered]@{ op = 'remove'; path = '/fields/' + $key }) }
        else { $ops.Add([ordered]@{ op = 'add'; path = '/fields/' + $key; value = $new }) }
        $changes.Add([pscustomobject][ordered]@{ Field = $key; Old = $current.PSObject.'Properties'[$key].Value; New = $new })
    }
    if ($AddTag) {
        $tags = New-Object System.Collections.Generic.List[string]
        foreach ($t in ([string]$current.Tags -split ';')) { if ($t.Trim()) { $tags.Add($t.Trim()) } }
        $added = $false
        foreach ($t in $AddTag) {
            if ($t.Trim() -and $tags -notcontains $t.Trim()) {
                $tags.Add($t.Trim())
                $added = $true
            }
        }
        if ($added) {
            $merged = $tags -join '; '
            $ops.Add([ordered]@{ op = 'add'; path = '/fields/System.Tags'; value = $merged })
            $changes.Add([pscustomobject][ordered]@{ Field = 'System.Tags'; Old = $current.Tags; New = $merged })
        }
    }

    $target = "workitem ${Id}: $($current.Title)"
    $tagNote = ''
    if ($keys -contains 'System.Tags') { $tagNote = ' System.Tags in -Fields replaces the whole tag string; use -AddTag to add tags.' }
    if ($changes.Count -eq 0) {
        return [pscustomobject][ordered]@{
            Mode = 'NoChange'; Action = 'Update'; Target = $target; Rev = $current.Rev; Changes = @(); Validated = $false
            Note = 'Nothing to change: all tags are already present.'
        }
    }
    $patchPath = '_apis/wit/workitems/' + $Id
    $null = Invoke-TfsPatch -Path ($patchPath + '?validateOnly=true') -Method PATCH -Ops $ops
    if (-not ($Commit -and $PSCmdlet.ShouldProcess("workitem $Id", 'Update work item'))) {
        $note = 'Nothing saved. Re-run with -Commit to apply.'
        if ($Commit) { $note = 'WhatIf: nothing saved (the write was not confirmed).' }
        return [pscustomobject][ordered]@{
            Mode = 'DryRun'; Action = 'Update'; Target = $target; Rev = $current.Rev; Changes = $changes.ToArray(); Validated = $true
            Note = $note + $tagNote
        }
    }
    $null = Invoke-TfsPatch -Path $patchPath -Method PATCH -Ops $ops
    $after = Get-TfsItem -Id $Id -Fields $readNames.ToArray()
    $result = New-Object System.Collections.Generic.List[object]
    foreach ($c in $changes) {
        $stored = $after.PSObject.'Properties'[$c.Field].Value
        $result.Add([pscustomobject][ordered]@{
                Field = $c.Field; Old = $c.Old; New = $c.'New'; Stored = $stored
                Match = ([string]$stored -ceq [string]$c.'New')
            })
    }
    [pscustomobject][ordered]@{
        Mode = 'Committed'; Action = 'Update'; Target = $target; Rev = $after.Rev; Changes = $result.ToArray(); Validated = $true
        Note = 'Saved. Stored is what was read back after the write.' + $tagNote
    }
}

#endregion Work item writes

#region Work item tree

<#
.SYNOPSIS
Shows the work item hierarchy below one item (children, grandchildren, ...): Id, ParentId, Level, Type, State, Title; or counts by state with -Summary.
.DESCRIPTION
Runs a recursive WorkItemLinks query (Hierarchy-Forward) and then fetches the fields in batches. The root is level 0. -Id must be an integer work item id (never a 'project\id' string). Rows follow the server order; levels are computed from the parent links. -Top limits the number of rows (0 means the configured DefaultTop, capped at MaxTop with a warning).
.PARAMETER Depth
Deepest level to keep; 0 (default) keeps every level.
.PARAMETER Summary
Return one object (Total, ByState) instead of the rows.
.EXAMPLE
Get-TfsTree -Id 1234 -Depth 2
.EXAMPLE
Get-TfsTree -Id 1234 -Summary
#>
function Get-TfsTree {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidateRange(1, 2147483647)][int]$Id,
        [ValidateRange(0, 100)][int]$Depth = 0,
        [int]$Top = 0,
        [switch]$Summary
    )

    Assert-TfsConfig
    $ctx = Get-TfsContext
    $n = Get-TfsTop -Top $Top
    $idText = $Id.ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $query = 'SELECT [' + $ctx.FieldId + '] FROM WorkItemLinks WHERE [Source].[' + $ctx.FieldId + '] = ' + $idText + " AND [System.Links.LinkType] = 'System.LinkTypes.Hierarchy-Forward' MODE (Recursive)"
    $resp = Invoke-Tfs -Path ($ctx.Proj + '/_apis/wit/wiql?$top=' + $n) -Method POST -Body @{ query = $query }

    $parentOf = @{}
    $order = New-Object System.Collections.Generic.List[int]
    foreach ($rel in $resp.workItemRelations) {
        $target = [int]$rel.'target'.'id'
        if ($order.Contains($target)) { continue }
        $order.Add($target)
        if ($null -ne $rel.source) { $parentOf[$target] = [int]$rel.source.'id' }
    }
    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($itemId in $order) {
        $level = 0
        $cursor = $itemId
        while ($parentOf.ContainsKey($cursor) -and $level -lt 100) {
            $cursor = $parentOf[$cursor]
            $level++
        }
        if ($Depth -gt 0 -and $level -gt $Depth) { continue }
        $parentValue = $null
        if ($parentOf.ContainsKey($itemId)) { $parentValue = $parentOf[$itemId] }
        $entries.Add(@{ Id = $itemId; ParentId = $parentValue; Level = $level })
    }
    $kept = @($entries | Select-Object -First $n)
    if ($kept.Count -eq 0) { return }

    $ids = New-Object System.Collections.Generic.List[int]
    foreach ($e in $kept) { $ids.Add([int]$e.'Id') }
    $byId = @{}
    foreach ($wi in (Get-TfsBatch -Ids $ids.ToArray() -Fields @($ctx.FieldId, 'System.WorkItemType', 'System.State', 'System.Title'))) { $byId[[int]$wi.'id'] = $wi }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($e in $kept) {
        $fields = $null
        if ($byId.ContainsKey([int]$e.'Id')) { $fields = $byId[[int]$e.'Id'].fields }
        $rows.Add([pscustomobject][ordered]@{
                Id       = [int]$e.'Id'
                ParentId = $e.ParentId
                Level    = [int]$e.Level
                Type     = $fields.'System.WorkItemType'
                State    = $fields.'System.State'
                Title    = $fields.'System.Title'
            })
    }
    if (-not $Summary) { return $rows.ToArray() }
    $byState = New-Object System.Collections.Generic.List[object]
    $groups = $rows | Group-Object -Property State | Sort-Object -Property @{ Expression = { $_.Count }; Descending = $true }, @{ Expression = { $_.'Name' }; Descending = $false }
    foreach ($g in $groups) { $byState.Add([pscustomobject][ordered]@{ State = [string]$g.'Name'; Count = $g.Count }) }
    [pscustomobject][ordered]@{ Total = $rows.Count; ByState = $byState.ToArray() }
}

#endregion Work item tree

Export-ModuleMember -Function Get-TfsMyItems, Get-TfsItem, Get-TfsTree, New-TfsItem, Set-TfsItem
