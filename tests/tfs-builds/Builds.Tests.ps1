# Pester tests for plugins/tfs/skills/tfs-builds/scripts/Builds.psm1 (Get-TfsBuildFailure, Get-TfsDeployed), against a mocked Invoke-WebRequest in tfs-core (test-only, never shipped).

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:CoreSrc = Join-Path $script:RepoRoot 'plugins/tfs/skills/tfs-core/scripts/Tfs.psm1'
    $script:ModuleSrc = Join-Path $script:RepoRoot 'plugins/tfs/skills/tfs-builds/scripts/Builds.psm1'
    $script:ScriptsDir = Join-Path $script:RepoRoot 'plugins/tfs/skills/tfs-builds/scripts'
    $script:SettingsFile = Join-Path $script:RepoRoot 'tests/tfs-builds/PSScriptAnalyzerSettings.psd1'
    $script:TBase = 'https://tfs.test.invalid/tfs/Coll'
    $script:ValidConfig = "@{ CollectionUrl = '$($script:TBase)'; Project = 'Proj' }"

    # Writes a config file named by CLAUDE_TFS_CONFIG, imports tfs-core and then Builds from the repo.
    function Import-BuildsUnderTest {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        $cfgFile = Join-Path $dir 'shared-tfs-config.psd1'
        Set-Content -LiteralPath $cfgFile -Value $script:ValidConfig -Encoding UTF8
        $env:CLAUDE_TFS_CONFIG = $cfgFile
        Remove-Module Builds, Tfs -Force -ErrorAction SilentlyContinue
        Import-Module $script:CoreSrc -Force -Global
        Import-Module $script:ModuleSrc -Force
    }

    function New-WebResponse {
        param([string]$Content)
        [pscustomobject]@{
            StatusCode       = 200
            Content          = $Content
            RawContentStream = [System.IO.MemoryStream]::new([System.Text.Encoding]::UTF8.GetBytes($Content))
        }
    }

    function New-HttpError {
        param([int]$Code, [string]$Message = '')
        $ex = [System.Net.WebException]::new("The remote server returned an error: ($Code).")
        $resp = [pscustomobject]@{ StatusCode = [System.Net.HttpStatusCode]$Code }
        Add-Member -InputObject $ex -MemberType NoteProperty -Name Response -Value $resp -Force
        $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'WebCmdletWebResponseException', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
        $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((ConvertTo-Json -InputObject @{ message = $Message } -Compress))
        return $rec
    }



    # Routes are matched in the order added against "METHOD URI" with -like. Unmatched calls throw, so tests are strict.
    function Add-Route {
        param([string]$Like, $Json, [string]$Text, [System.Management.Automation.ErrorRecord]$ErrorRecord, [scriptblock]$Handler, [switch]$Empty)
        $route = @{ Like = $Like; Response = $null; ErrorRecord = $ErrorRecord; Handler = $Handler }
        if ($PSBoundParameters.ContainsKey('Json')) { $route.Response = New-WebResponse (ConvertTo-Json -InputObject $Json -Depth 20 -Compress) }
        elseif ($PSBoundParameters.ContainsKey('Text')) { $route.Response = New-WebResponse $Text }
        elseif ($Empty) { $route.Response = New-WebResponse '' }
        $global:TfsTestRoutes.Add($route)
    }

    function Register-WebMock {
        $global:TfsTestRoutes = [System.Collections.Generic.List[object]]::new()
        $global:TfsTestCalls = [System.Collections.Generic.List[object]]::new()
        Mock Invoke-WebRequest -ModuleName Tfs -MockWith {
            # [uri].ToString() unescapes, so use OriginalString to see what the module really asked for.
            $uriText = $Uri.OriginalString
            $bodyText = $null
            if ($Body -is [byte[]]) { $bodyText = [System.Text.Encoding]::UTF8.GetString($Body) }
            elseif ($null -ne $Body) { $bodyText = [string]$Body }
            $firstByte = $null
            if ($Body -is [byte[]] -and $Body.Length -gt 0) { $firstByte = $Body[0] }
            # pwsh 7.4 renamed the canonical parameter behind the TimeoutSec alias.
            $timeout = $null
            foreach ($name in 'TimeoutSec', 'ConnectionTimeoutSeconds', 'OperationTimeoutSeconds') {
                if ($null -eq $timeout -and $PesterBoundParameters.ContainsKey($name)) { $timeout = $PesterBoundParameters[$name] }
            }
            $global:TfsTestCalls.Add([pscustomobject]@{
                    Method = [string]$Method; Uri = $uriText; Body = $bodyText; BodyIsBytes = ($Body -is [byte[]])
                    FirstByte = $firstByte; ContentType = $PesterBoundParameters.ContentType; TimeoutSec = $timeout; MaxRedirect = $PesterBoundParameters['MaximumRedirection']; Bound = @($PesterBoundParameters.Keys)
                })
            # -OutFile downloads: write fixed bytes, as the real cmdlet saves the body to the file.
            if ($PesterBoundParameters.ContainsKey('OutFile')) { [IO.File]::WriteAllBytes($PesterBoundParameters.OutFile, [byte[]](0, 1, 255)) }
            foreach ($r in $global:TfsTestRoutes) {
                if ("$Method $uriText" -like $r.Like) {
                    if ($r.Handler) {
                        $out = & $r.Handler $uriText $Method $bodyText
                        if ($out -is [System.Management.Automation.ErrorRecord]) { throw $out }
                        return $out
                    }
                    if ($r.ErrorRecord) { throw $r.ErrorRecord }
                    return $r.Response
                }
            }
            throw "unexpected call: $Method $uriText"
        }
    }

    function Initialize-TfsTest {
        Import-BuildsUnderTest
        Register-WebMock
    }

    function Assert-NoHost {
        param($Value)
        (ConvertTo-Json -InputObject $Value -Depth 10) | Should -Not -Match 'tfs\.test\.invalid'
    }

    function Reset-TfsRoutes {
        $global:TfsTestRoutes.Clear()
        $global:TfsTestCalls.Clear()
    }
}

AfterAll {
    Remove-Variable -Name TfsTestRoutes, TfsTestCalls -Scope Global -ErrorAction SilentlyContinue
    Remove-Module Builds, Tfs -Force -ErrorAction SilentlyContinue
    Remove-Item env:CLAUDE_TFS_CONFIG -ErrorAction SilentlyContinue
}

Describe 'Static checks' {
    It 'PSScriptAnalyzer reports zero findings with the 5.1 compatibility settings' {
        $findings = @(Invoke-ScriptAnalyzer -Path $script:ScriptsDir -Recurse -Settings $script:SettingsFile)
        ($findings | ForEach-Object { "$($_.RuleName) $($_.ScriptName):$($_.Line) $($_.Message)" }) | Should -BeNullOrEmpty
    }

    It 'ships Builds.psm1 as UTF-8 BOM, CRLF and ASCII-only' {
        $bytes = [System.IO.File]::ReadAllBytes($script:ModuleSrc)
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
        $body = $bytes[3..($bytes.Length - 1)]
        @($body | Where-Object { $_ -gt 127 }) | Should -BeNullOrEmpty
        $text = [System.Text.Encoding]::ASCII.GetString($body)
        ([regex]::Matches($text, "(?<!`r)`n")).Count | Should -Be 0
        $text | Should -Match "`r`n"
    }

    It 'never writes a variable followed by ? inside a URL string (PowerShell reads it as part of the name)' {
        $text = Get-Content -LiteralPath $script:ModuleSrc -Raw
        [regex]::Matches($text, '(?<!\{)\$[A-Za-z_]\w*\?') | Should -BeNullOrEmpty
    }

    It 'contains no file-writing, certificate-bypass or other forbidden commands' {
        $text = Get-Content -LiteralPath $script:ModuleSrc -Raw
        [regex]::Matches($text, '\b(Out-File|Set-Content|Add-Content|New-Item|Export-Csv|Write-Host|SkipCertificateCheck|ServerCertificateValidationCallback)\b') | Should -BeNullOrEmpty
    }

    It 'contains no domain-like member access (the file travels by mail)' {
        $lines = Get-Content -LiteralPath $script:ModuleSrc | Where-Object { $_ -notmatch '^\s*#' }
        @($lines | Where-Object { $_ -match '\w\.(name|id|page|zip|new|app|dev|io|md|sh|to|is|in|me|co|info|net|com|org)\b' }) | Should -BeNullOrEmpty
    }

    It 'exports exactly Get-TfsBuildFailure and Get-TfsDeployed' {
        Import-BuildsUnderTest
        $m = Get-Module Builds
        @($m.ExportedFunctions.Keys | Sort-Object) | Should -Be @('Get-TfsBuildFailure', 'Get-TfsDeployed')
        @($m.ExportedVariables.Keys) | Should -BeNullOrEmpty
        @($m.ExportedAliases.Keys) | Should -BeNullOrEmpty
    }
}

Describe 'Get-TfsBuildFailure' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    BeforeAll {
        $script:Token52 = ('a1b2c3d4e5' * 5) + 'xy'
        function New-BuildFixture {
            @{
                id = 77; buildNumber = '20261102.3'; status = 'completed'; result = 'failed'
                sourceBranch = 'refs/heads/feature/x'; sourceVersion = '0123456789abcdef0123456789abcdef01234567'
                definition = @{ id = 5; name = 'CI svc'; url = "$($script:TBase)/Proj/_apis/build/Definitions/5" }
                requestedFor = @{ displayName = 'Dana Levi'; uniqueName = 'dana@example.invalid' }
                _links = @{ web = @{ href = "$($script:TBase)/Proj/_build/results?buildId=77" } }
            }
        }
        function New-TimelineFixture {
            param([int]$ErrorCount = 1)
            $errors = @(1..$ErrorCount | ForEach-Object { @{ type = 'error'; message = "error E$_ ; expected password=hunter2" } })
            @{ records = @(
                    @{ type = 'Stage'; name = 'Stage1'; result = 'failed'; log = $null; issues = @() }
                    @{ type = 'Job'; name = 'Job1'; result = 'failed'; log = @{ id = 3 }; issues = @() }
                    @{ type = 'Task'; name = 'Init'; result = 'succeeded'; log = @{ id = 8 }; issues = @() }
                    @{ type = 'Task'; name = 'Compile'; result = 'failed'; log = @{ id = 9; url = "$($script:TBase)/log/9" }; issues = @($errors + @{ type = 'warning'; message = 'just a warning' }) }
                    @{ type = 'Task'; name = 'Publish'; result = 'canceled'; log = @{ id = 10 }; issues = @() }
                )
            }
        }
        function Add-RangeLogRoute {
            # Serves lines "line N" for the requested startLine..endLine; the last lines carry secrets and the host.
            Add-Route -Like 'GET */_apis/build/builds/77/logs/9[?]*' -Handler {
                param($Uri, $Method, $Body)
                $start = 1; $end = 120
                if ($Uri -match 'startLine=(\d+)&endLine=(\d+)') { $start = [int]$Matches[1]; $end = [int]$Matches[2] }
                $lines = foreach ($i in $start..$end) {
                    switch ($i) {
                        118 { 'connect password=hunter2' }
                        119 { 'Authorization: Bearer abc.def.ghi' }
                        120 { "fetch https://tfs.test.invalid/tfs/Coll/x token $($script:Token52)" }
                        default { "line $i" }
                    }
                }
                New-WebResponse (($lines -join "`r`n") + "`r`n")
            }
        }
        function Add-BuildRoutes {
            param([int]$ErrorCount = 1, [switch]$NoLineCount)
            Add-Route -Like 'GET */_apis/build/builds/77[?]*' -Json (New-BuildFixture)
            Add-Route -Like 'GET */_apis/build/builds/77/timeline[?]*' -Json (New-TimelineFixture -ErrorCount $ErrorCount)
            if ($NoLineCount) { Add-Route -Like 'GET */_apis/build/builds/77/logs[?]*' -Json @{ value = @(@{ id = 9 }) } }
            else { Add-Route -Like 'GET */_apis/build/builds/77/logs[?]*' -Json @{ value = @(@{ id = 8; lineCount = 4 }, @{ id = 9; lineCount = 120 }) } }
        }
    }

    It 'returns the build facts, failed steps with tasks first, and no requester or URLs' {
        Add-BuildRoutes
        Add-RangeLogRoute
        $r = Get-TfsBuildFailure -Id 77
        $r.PSObject.Properties.Name | Should -Be @('Id', 'BuildNumber', 'Definition', 'Status', 'Result', 'Branch', 'Sha', 'FailedSteps', 'LogStep', 'LogTail')
        $r.Id | Should -Be 77
        $r.BuildNumber | Should -Be '20261102.3'
        $r.Definition | Should -Be 'CI svc'
        $r.Status | Should -Be 'completed'
        $r.Result | Should -Be 'failed'
        $r.Branch | Should -Be 'feature/x'
        $r.Sha | Should -Be '01234567'
        @($r.FailedSteps.Step) | Should -Be @('Compile', 'Publish', 'Stage1', 'Job1')
        @($r.FailedSteps.Result) | Should -Be @('failed', 'canceled', 'failed', 'failed')
        $r.FailedSteps[0].Type | Should -Be 'Task'
        $r.LogStep | Should -Be 'Compile'
        (ConvertTo-Json -InputObject $r -Depth 10) | Should -Not -Match 'example\.invalid|Dana'
        Assert-NoHost $r
    }

    It 'keeps only error issues, masked, at most 10 per step' {
        Add-BuildRoutes -ErrorCount 12
        Add-RangeLogRoute
        $r = Get-TfsBuildFailure -Id 77
        $errors = @($r.FailedSteps[0].Errors)
        $errors.Count | Should -Be 10
        $errors[0] | Should -Be 'error E1 ; expected password=***'
        @($r.FailedSteps[1].Errors).Count | Should -Be 0
    }

    It 'reads exactly the last 40 lines of the first failed task log using the line count' {
        Add-BuildRoutes
        Add-RangeLogRoute
        $r = Get-TfsBuildFailure -Id 77
        $logCall = $global:TfsTestCalls | Where-Object { $_.Uri -like '*/logs/9?*' }
        $logCall.Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/Proj/_apis/build/builds/77/logs/9?startLine=81&endLine=120&api-version=6.0'
        @($r.LogTail).Count | Should -Be 40
        $r.LogTail[0] | Should -Be 'line 81'
        $r.LogTail[36] | Should -Be 'line 117'
    }

    It 'masks passwords, bearer tokens, 52-character tokens and the host in the log tail' {
        Add-BuildRoutes
        Add-RangeLogRoute
        $tail = @((Get-TfsBuildFailure -Id 77).LogTail)
        $tail[37] | Should -Be 'connect password=***'
        $tail[38] | Should -Be 'Authorization=*** ***'
        $tail[39] | Should -Be 'fetch <base>/x token ***'
        ($tail -join "`n") | Should -Not -Match 'hunter2|abc\.def|tfs\.test\.invalid|a1b2c3d4e5'
    }

    It 'caps -TailLines at MaxLogTailLines with a warning and honours a smaller value' {
        Add-BuildRoutes
        Add-RangeLogRoute
        $null = Get-TfsBuildFailure -Id 77 -TailLines 500 -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Be 'TailLines capped at 200'
        ($global:TfsTestCalls | Where-Object { $_.Uri -like '*/logs/9?*' }).Uri | Should -BeLike '*logs/9?startLine=1&endLine=120&*'
        Reset-TfsRoutes
        Add-BuildRoutes
        Add-RangeLogRoute
        @((Get-TfsBuildFailure -Id 77 -TailLines 5).LogTail).Count | Should -Be 5
    }

    It 'still returns at most N lines when the server ignores the line range' {
        Add-BuildRoutes
        Add-Route -Like 'GET */_apis/build/builds/77/logs/9[?]*' -Text ((1..120 | ForEach-Object { "line $_" }) -join "`n")
        $tail = @((Get-TfsBuildFailure -Id 77).LogTail)
        $tail.Count | Should -Be 40
        $tail[39] | Should -Be 'line 120'
    }

    It 'fetches the whole log and tails it when the logs list has no line count' {
        Add-BuildRoutes -NoLineCount
        Add-Route -Like 'GET */_apis/build/builds/77/logs/9[?]api-version=6.0' -Text ((1..50 | ForEach-Object { "line $_" }) -join "`n")
        $tail = @((Get-TfsBuildFailure -Id 77 -TailLines 3).LogTail)
        $tail | Should -Be @('line 48', 'line 49', 'line 50')
    }

    It 'returns no log step and no log calls when no failed task has a log' {
        Add-Route -Like 'GET */_apis/build/builds/77[?]*' -Json (New-BuildFixture)
        Add-Route -Like 'GET */_apis/build/builds/77/timeline[?]*' -Json @{ records = @(@{ type = 'Stage'; name = 'S'; result = 'failed'; log = $null; issues = @() }) }
        $r = Get-TfsBuildFailure -Id 77
        $r.LogStep | Should -BeNullOrEmpty
        @($r.LogTail).Count | Should -Be 0
        @($global:TfsTestCalls | Where-Object { $_.Uri -like '*/logs*' }).Count | Should -Be 0
    }

    It 'copes with a build that never started (no timeline)' {
        Add-Route -Like 'GET */_apis/build/builds/77[?]*' -Json (New-BuildFixture)
        Add-Route -Like 'GET */_apis/build/builds/77/timeline[?]*' -Empty
        $r = Get-TfsBuildFailure -Id 77
        @($r.FailedSteps).Count | Should -Be 0
    }
}

Describe 'Get-TfsDeployed' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    BeforeAll {
        function New-ReleaseDefinitions {
            @{ value = @(
                    @{ id = 2; name = 'Svc-B'; environments = @(@{ id = 30; name = 'QA' }) }
                    @{ id = 1; name = 'Svc-A'; environments = @(@{ id = 10; name = 'Dev' }, @{ id = 20; name = 'Prod' }); url = "$($script:TBase)/x" }
                    @{ id = 3; name = 'Other'; environments = @(@{ id = 40; name = 'Dev' }) }
                )
            }
        }
        function New-DeploymentFixture {
            param([int]$ReleaseId, [string]$ReleaseName, [string]$Version)
            $release = @{ id = $ReleaseId; name = $ReleaseName; url = "$($script:TBase)/rel/$ReleaseId" }
            if ($Version) { $release.artifacts = @(@{ isPrimary = $false; definitionReference = @{ version = @{ name = 'other' } } }, @{ isPrimary = $true; definitionReference = @{ version = @{ name = $Version } } }) }
            @{ value = @(@{ id = 900; release = $release; completedOn = '2026-11-02T13:05:09Z'; deploymentStatus = 'succeeded'; requestedFor = @{ displayName = 'Dana Levi' } }) }
        }
    }

    It 'matches definitions by name text, sorted, and asks for the latest succeeded deployment per environment' {
        Add-Route -Like 'GET */Proj/_apis/release/definitions?*' -Json (New-ReleaseDefinitions)
        Add-Route -Like 'GET */_apis/release/deployments?definitionId=1&definitionEnvironmentId=10&*' -Json (New-DeploymentFixture 11 'Release-11' '1.4.2')
        Add-Route -Like 'GET */_apis/release/deployments?*' -Json @{ value = @() }
        $r = @(Get-TfsDeployed -Definition 'svc')
        $global:TfsTestCalls[0].Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/Proj/_apis/release/definitions?searchText=svc&$expand=environments&api-version=6.0'
        @($r | ForEach-Object { "$($_.Definition)/$($_.Environment)" }) | Should -Be @('Svc-A/Dev', 'Svc-A/Prod', 'Svc-B/QA')
        $r[0].PSObject.Properties.Name | Should -Be @('Definition', 'Environment', 'Release', 'ArtifactVersion', 'Completed')
        $r[0].Release | Should -Be 'Release-11'
        $r[0].ArtifactVersion | Should -Be '1.4.2'
        $r[0].Completed | Should -Be '2026-11-02 13:05'
        $dep = $global:TfsTestCalls | Where-Object { $_.Uri -like '*deployments?definitionId=1&definitionEnvironmentId=10*' }
        $dep.Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/Proj/_apis/release/deployments?definitionId=1&definitionEnvironmentId=10&deploymentStatus=succeeded&$top=1&api-version=6.0'
        (ConvertTo-Json -InputObject $r) | Should -Not -Match 'Dana'
        Assert-NoHost $r
    }

    It "reports 'none' for an environment without a succeeded deployment" {
        Add-Route -Like 'GET */Proj/_apis/release/definitions?*' -Json (New-ReleaseDefinitions)
        Add-Route -Like 'GET */_apis/release/deployments?*' -Json @{ value = @() }
        $r = @(Get-TfsDeployed -Definition 'Svc-B')
        $r.Count | Should -Be 1
        $r[0].Release | Should -Be 'none'
        $r[0].ArtifactVersion | Should -Be ''
        $r[0].Completed | Should -Be ''
    }

    It "isolates a failing environment as 'error: HTTP n' and keeps the others" {
        Add-Route -Like 'GET */Proj/_apis/release/definitions?*' -Json (New-ReleaseDefinitions)
        Add-Route -Like 'GET */_apis/release/deployments?definitionId=1&definitionEnvironmentId=10&*' -ErrorRecord (New-HttpError 403 'denied')
        Add-Route -Like 'GET */_apis/release/deployments?*' -Json (New-DeploymentFixture 11 'Release-11' '1.0')
        $r = @(Get-TfsDeployed -Definition 'Svc-A')
        $r[0].Release | Should -Be 'error: HTTP 403'
        $r[1].Release | Should -Be 'Release-11'
    }

    It 'filters environments by wildcard and only queries those' {
        Add-Route -Like 'GET */Proj/_apis/release/definitions?*' -Json (New-ReleaseDefinitions)
        Add-Route -Like 'GET */_apis/release/deployments?*' -Json (New-DeploymentFixture 11 'Release-11' '1.0')
        $r = @(Get-TfsDeployed -Definition 'Svc-A' -Environment 'Pro*')
        @($r.Environment) | Should -Be @('Prod')
        @($global:TfsTestCalls | Where-Object { $_.Uri -like '*deployments*' }).Count | Should -Be 1
    }

    It 'falls back to reading the release once when the deployment carries no artifacts' {
        Add-Route -Like 'GET */Proj/_apis/release/definitions?*' -Json (New-ReleaseDefinitions)
        Add-Route -Like 'GET */_apis/release/deployments?*' -Json (New-DeploymentFixture 12 'Release-12' $null)
        Add-Route -Like 'GET */Proj/_apis/release/releases/12?*' -Json @{ id = 12; name = 'Release-12'; artifacts = @(@{ isPrimary = $true; definitionReference = @{ version = @{ name = '2.0.0' } } }) }
        $r = @(Get-TfsDeployed -Definition 'Svc-B')
        $r[0].ArtifactVersion | Should -Be '2.0.0'
        @($global:TfsTestCalls | Where-Object { $_.Uri -like '*/releases/12?*' }).Count | Should -Be 1
    }

    It 'leaves ArtifactVersion empty when neither source has artifacts' {
        Add-Route -Like 'GET */Proj/_apis/release/definitions?*' -Json (New-ReleaseDefinitions)
        Add-Route -Like 'GET */_apis/release/deployments?*' -Json (New-DeploymentFixture 12 'Release-12' $null)
        Add-Route -Like 'GET */Proj/_apis/release/releases/12?*' -Json @{ id = 12; name = 'Release-12' }
        @(Get-TfsDeployed -Definition 'Svc-B')[0].ArtifactVersion | Should -Be ''
    }

    It 'honours a wildcard pattern, removing wildcards from the server search text' {
        Add-Route -Like 'GET */Proj/_apis/release/definitions?*' -Json (New-ReleaseDefinitions)
        Add-Route -Like 'GET */_apis/release/deployments?*' -Json @{ value = @() }
        $r = @(Get-TfsDeployed -Definition 'Svc-?' -Environment 'QA')
        $global:TfsTestCalls[0].Uri | Should -BeLike '*definitions?searchText=Svc-&*'
        @($r.Definition) | Should -Be @('Svc-B')
    }

    It 'limits the definitions to -MaxDefinitions with a warning that says how many matched' {
        Add-Route -Like 'GET */Proj/_apis/release/definitions?*' -Json (New-ReleaseDefinitions)
        Add-Route -Like 'GET */_apis/release/deployments?*' -Json @{ value = @() }
        $r = @(Get-TfsDeployed -Definition 'svc' -MaxDefinitions 1 -WarningVariable w -WarningAction SilentlyContinue)
        "$w" | Should -Be 'Definitions matched: 2; showing 1 (raise -MaxDefinitions)'
        @($r.Definition | Select-Object -Unique) | Should -Be @('Svc-A')
        $r.Count | Should -Be 2
    }

    It 'defaults to 3 definitions and caps -MaxDefinitions at 10 with a warning' {
        $defs = @(1..12 | ForEach-Object { @{ id = $_; name = ('Rel{0:D2}' -f $_); environments = @(@{ id = $_ * 10; name = 'Prod' }) } })
        Add-Route -Like 'GET */Proj/_apis/release/definitions?*' -Json @{ value = $defs }
        Add-Route -Like 'GET */_apis/release/deployments?*' -Json @{ value = @() }
        @(Get-TfsDeployed -Definition 'Rel' -WarningAction SilentlyContinue).Count | Should -Be 3
        $r = @(Get-TfsDeployed -Definition 'Rel' -MaxDefinitions 50 -WarningVariable w -WarningAction SilentlyContinue)
        $r.Count | Should -Be 10
        "$w" | Should -BeLike '*MaxDefinitions capped at 10*'
    }

    It 'warns and returns nothing when no definition matches' {
        Add-Route -Like 'GET */Proj/_apis/release/definitions?*' -Json (New-ReleaseDefinitions)
        $r = @(Get-TfsDeployed -Definition 'nomatch' -WarningVariable w -WarningAction SilentlyContinue)
        $r.Count | Should -Be 0
        "$w" | Should -Be 'No release definition matches nomatch'
    }
}

Describe 'Get-TfsBuildFailure limits' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    BeforeAll {
        function Add-LimitBuildRoutes {
            param($Records)
            Add-Route -Like 'GET */_apis/build/builds/77[?]*' -Json @{ id = 77; buildNumber = '1'; status = 'completed'; result = 'failed'; sourceBranch = 'refs/heads/main'; sourceVersion = 'abcdef0123456789'; definition = @{ name = 'D' } }
            Add-Route -Like 'GET */_apis/build/builds/77/timeline[?]*' -Json @{ records = $Records }
        }
    }

    It 'returns at most 10 failed steps when 12 failed' {
        Add-LimitBuildRoutes -Records @(1..12 | ForEach-Object { @{ type = 'Task'; name = "Step$_"; result = 'failed'; log = $null; issues = @() } })
        $r = Get-TfsBuildFailure -Id 77
        @($r.FailedSteps).Count | Should -Be 10
        $r.FailedSteps[0].Step | Should -Be 'Step1'
    }

    It 'masks an error issue before cutting it to 300 characters (a secret that straddles the cut must not leak)' {
        $long = ('y ' * 140) + 'tok ' + ('a1b2c3d4e5' * 5) + 'xy' + ' password=hunter2 ' + ('z' * 100)
        Add-LimitBuildRoutes -Records @(@{ type = 'Task'; name = 'T'; result = 'failed'; log = $null; issues = @(@{ type = 'error'; message = $long }) })
        $msg = (Get-TfsBuildFailure -Id 77).FailedSteps[0].Errors[0]
        $msg.Length | Should -BeLessOrEqual 300
        $msg | Should -Not -Match 'a1b2c3d4e5|hunter2'
    }
}

