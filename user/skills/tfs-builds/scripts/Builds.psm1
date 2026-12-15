# Builds.psm1: Azure DevOps Server (TFS 2020) builds and releases for Windows PowerShell 5.1: why a build failed, what is deployed where. Uses Invoke-Tfs from the tfs-core skill.

$script:TfsModule = Join-Path (Join-Path (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'tfs-core') 'scripts') 'Tfs.psm1'
if (-not (Get-Command Invoke-Tfs -ErrorAction SilentlyContinue)) {
    if (-not (Test-Path -LiteralPath $script:TfsModule)) { throw 'Builds.psm1 needs the tfs-core skill next to it (skills\tfs-core\scripts\Tfs.psm1)' }
    Import-Module $script:TfsModule -Global
}

#region Builds and releases

<#
.SYNOPSIS
Explains a failed build: facts, failed/canceled steps with their error issues, and the masked tail of the first failed task log.
.DESCRIPTION
FailedSteps lists tasks first, then stages and jobs, at most 10 steps and 10 error issues per step. LogTail is the last -TailLines lines of the first failed task that has a log, with secrets and the server name masked.
.PARAMETER TailLines
Log lines to return; 0 means the configured LogTailLines, larger than MaxLogTailLines is capped with a warning.
.EXAMPLE
Get-TfsBuildFailure -Id 4711
#>
function Get-TfsBuildFailure {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][int]$Id,
        [int]$TailLines = 0
    )

    Assert-TfsConfig
    $ctx = Get-TfsContext
    $tail = $TailLines
    if ($tail -le 0) { $tail = [int](Get-TfsSetting -Name LogTailLines) }
    if ($tail -gt (Get-TfsSetting -Name MaxLogTailLines)) {
        Write-Warning "TailLines capped at $(Get-TfsSetting -Name MaxLogTailLines)"
        $tail = [int](Get-TfsSetting -Name MaxLogTailLines)
    }
    $buildPath = $ctx.Proj + '/_apis/build/builds/' + $Id
    $build = Invoke-Tfs -Path $buildPath
    $timeline = Invoke-Tfs -Path ($buildPath + '/timeline')

    $tasks = New-Object System.Collections.Generic.List[object]
    $others = New-Object System.Collections.Generic.List[object]
    foreach ($rec in $timeline.records) {
        if ($rec.result -eq 'failed' -or $rec.result -eq 'canceled') {
            if ($rec.type -eq 'Task') { $tasks.Add($rec) } else { $others.Add($rec) }
        }
    }
    $steps = New-Object System.Collections.Generic.List[object]
    $tasks.AddRange($others)   # tasks first, then stages and jobs
    foreach ($rec in ($tasks | Select-Object -First 10)) {
        $errors = New-Object System.Collections.Generic.List[string]
        foreach ($issue in $rec.issues) {
            if ($issue.type -eq 'error' -and $errors.Count -lt 10) {
                $message = (Hide-TfsSecret -Text ([string]$issue.message)).Trim()
                if ($message.Length -gt 300) { $message = $message.Substring(0, 300) }
                $errors.Add($message)
            }
        }
        $steps.Add([pscustomobject][ordered]@{ Step = $rec.'name'; Type = $rec.type; Result = $rec.result; Errors = $errors.ToArray() })
    }

    $logStep = $null
    $logLines = New-Object System.Collections.Generic.List[string]
    $logRec = $tasks | Where-Object { $_.type -eq 'Task' -and $_.log -and $_.log.'id' } | Select-Object -First 1
    if ($null -ne $logRec) {
        $logStep = $logRec.'name'
        $logId = [int]$logRec.log.'id'
        $lineCount = 0
        foreach ($entry in (Invoke-Tfs -Path ($buildPath + '/logs')).value) {
            if ([int]$entry.'id' -eq $logId -and $entry.PSObject.'Properties'['lineCount']) { $lineCount = [int]$entry.lineCount }
        }
        if ($lineCount -gt 0) {
            $start = [Math]::Max(1, $lineCount - $tail + 1)
            $text = Invoke-Tfs -Path ($buildPath + '/logs/' + $logId + '?startLine=' + $start + '&endLine=' + $lineCount) -Raw
        }
        else {
            $text = Invoke-Tfs -Path ($buildPath + '/logs/' + $logId) -Raw
        }
        $clean = ([string]$text).TrimEnd("`r", "`n")
        if ($clean.Length -gt 0) {
            foreach ($line in ($clean -split '\r?\n' | Select-Object -Last $tail)) { $logLines.Add((Hide-TfsSecret -Text $line)) }
        }
    }

    $sha = [string]$build.sourceVersion
    if ($sha.Length -gt 8) { $sha = $sha.Substring(0, 8) }
    [pscustomobject][ordered]@{
        Id          = [int]$build.'id'
        BuildNumber = $build.buildNumber
        Definition  = $build.definition.'name'
        Status      = $build.status
        Result      = $build.result
        Branch      = Format-TfsRef -Ref $build.sourceBranch
        Sha         = $sha
        FailedSteps = $steps.ToArray()
        LogStep     = $logStep
        LogTail     = $logLines.ToArray()
    }
}

function Get-TfsArtifactVersion {
    [CmdletBinding()]
    [OutputType([string])]
    param($Release)

    # Returns $null when the release object carries no artifacts (so the caller can fall back to reading the release).
    if ($null -eq $Release -or -not $Release.PSObject.'Properties'['artifacts']) { return $null }
    $first = $null
    $primary = $null
    foreach ($a in $Release.artifacts) {
        if ($null -eq $first) { $first = $a }
        if ($a.isPrimary -and $null -eq $primary) { $primary = $a }
    }
    $pick = $primary
    if ($null -eq $pick) { $pick = $first }
    if ($null -eq $pick) { return $null }
    return [string]$pick.definitionReference.version.'name'
}

<#
.SYNOPSIS
Shows what is deployed: for each environment of the matching release definitions, the latest succeeded deployment (Release, ArtifactVersion, Completed).
.DESCRIPTION
-Definition without wildcards matches names containing the text. Per environment an error is reported as 'error: HTTP n' and no deployment as 'none'. ArtifactVersion comes from the primary artifact (read from the deployment, else from the release; shape not verified on the real server).
.PARAMETER MaxDefinitions
Definitions inspected; 0 means the configured DeployedDefaultDefinitions, larger than DeployedMaxDefinitions is capped with a warning.
.EXAMPLE
Get-TfsDeployed -Definition billing -Environment 'Prod*'
#>
function Get-TfsDeployed {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Definition,
        [string]$Environment = '*',
        [int]$MaxDefinitions = 0
    )

    Assert-TfsConfig
    $ctx = Get-TfsContext
    $max = $MaxDefinitions
    if ($max -le 0) { $max = [int](Get-TfsSetting -Name DeployedDefaultDefinitions) }
    if ($max -gt (Get-TfsSetting -Name DeployedMaxDefinitions)) {
        Write-Warning "MaxDefinitions capped at $(Get-TfsSetting -Name DeployedMaxDefinitions)"
        $max = [int](Get-TfsSetting -Name DeployedMaxDefinitions)
    }
    $query = ''
    # The server search is a plain contains-match: send only the longest literal part; -like below stays the exact filter.
    $searchText = ($Definition -split '[*?]' | Sort-Object -Property Length -Descending | Select-Object -First 1)
    if ($searchText) { $query = 'searchText=' + [uri]::EscapeDataString($searchText) + '&' }
    $resp = Invoke-Tfs -Path ($ctx.Proj + '/_apis/release/definitions?' + $query + '$expand=environments')
    $pattern = $Definition
    if ($Definition -notmatch '[*?]') { $pattern = '*' + $Definition + '*' }
    $found = New-Object System.Collections.Generic.List[object]
    foreach ($d in $resp.value) { if ($d.'name' -like $pattern) { $found.Add($d) } }
    if ($found.Count -eq 0) {
        Write-Warning "No release definition matches $Definition"
        return
    }
    if ($found.Count -gt $max) { Write-Warning "Definitions matched: $($found.Count); showing $max (raise -MaxDefinitions)" }
    $releaseCache = @{}
    foreach ($def in ($found | Sort-Object -Property name | Select-Object -First $max)) {
        foreach ($stage in $def.environments) {
            if ($stage.'name' -notlike $Environment) { continue }
            $defId = [long]$def.'id'
            $stageId = [long]$stage.'id'
            $row = [ordered]@{ Definition = $def.'name'; Environment = $stage.'name'; Release = 'none'; ArtifactVersion = ''; Completed = '' }
            try {
                $path = $ctx.Proj + '/_apis/release/deployments?definitionId=' + $defId + '&definitionEnvironmentId=' + $stageId + '&deploymentStatus=succeeded&$top=1'
                $latest = $null
                foreach ($x in (Invoke-Tfs -Path $path).value) { if ($null -eq $latest) { $latest = $x } }
                if ($null -ne $latest) {
                    $row.Release = $latest.release.'name'
                    $row.Completed = Format-TfsDate -Value $latest.completedOn
                    $version = Get-TfsArtifactVersion -Release $latest.release
                    if ($null -eq $version -and $latest.release.'id') {
                        $releaseId = [long]$latest.release.'id'
                        if (-not $releaseCache.ContainsKey($releaseId)) {
                            # A failed fallback is cached as its error label, so it is shown and not retried for the same release.
                            try { $releaseCache[$releaseId] = Invoke-Tfs -Path ($ctx.Proj + '/_apis/release/releases/' + $releaseId) }
                            catch { $releaseCache[$releaseId] = 'error: ' + (Get-TfsErrorInfo -ErrorRecord $_).Label }
                        }
                        $cached = $releaseCache[$releaseId]
                        if ($cached -is [string]) { $version = $cached }
                        else { $version = Get-TfsArtifactVersion -Release $cached }
                    }
                    if ($null -ne $version) { $row.ArtifactVersion = $version }
                }
            }
            catch {
                $row.Release = 'error: ' + (Get-TfsErrorInfo -ErrorRecord $_).Label
                $row.ArtifactVersion = ''
                $row.Completed = ''
            }
            [pscustomobject]$row
        }
    }
}

#endregion Builds and releases

Export-ModuleMember -Function Get-TfsBuildFailure, Get-TfsDeployed
