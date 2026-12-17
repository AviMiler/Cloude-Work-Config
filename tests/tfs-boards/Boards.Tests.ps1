# Pester tests for plugins/tfs/skills/tfs-boards/scripts/Boards.psm1 (on top of tfs-core Tfs.psm1) against a mocked Invoke-WebRequest (test-only, never shipped).

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:ScriptsDir = Join-Path $script:RepoRoot 'plugins/tfs/skills/tfs-boards/scripts'
    $script:ModuleSrc = Join-Path $script:ScriptsDir 'Boards.psm1'
    $script:CoreSrc = Join-Path $script:RepoRoot 'plugins/tfs/skills/tfs-core/scripts/Tfs.psm1'
    $script:ConfigSrc = Join-Path $script:RepoRoot 'user/tfs-config.template.psd1'
    $script:SettingsFile = Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1'
    $script:TBase = 'https://tfs.test.invalid/tfs/Coll'
    $script:ValidConfig = "@{ CollectionUrl = '$($script:TBase)'; Project = 'Proj' }"
    $script:Hebrew = -join ([char[]](0x05E9, 0x05DC, 0x05D5, 0x05DD, 0x20, 0x05E2, 0x05D5, 0x05DC, 0x05DD))

    # Copies tfs-core into a fresh folder under TestDrive, writes the given config text (or the shipped template) to a separate
    # config file named by CLAUDE_TFS_CONFIG, and imports tfs-core, then Boards. Returns the import warnings.
    function Import-TfsUnderTest {
        param([string]$ConfigBody = $script:ValidConfig, [switch]$UseShippedConfig)
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        Copy-Item -LiteralPath $script:CoreSrc -Destination (Join-Path $dir 'Tfs.psm1')
        $cfgFile = Join-Path $dir 'shared-tfs-config.psd1'
        if ($UseShippedConfig) {
            Copy-Item -LiteralPath $script:ConfigSrc -Destination $cfgFile
        }
        else {
            Set-Content -LiteralPath $cfgFile -Value $ConfigBody -Encoding UTF8
        }
        $env:CLAUDE_TFS_CONFIG = $cfgFile
        Remove-Module Tfs -Force -ErrorAction SilentlyContinue
        Remove-Module Boards -Force -ErrorAction SilentlyContinue
        $output = Import-Module (Join-Path $dir 'Tfs.psm1') -Global -Force 3>&1
        Import-Module $script:ModuleSrc -Force
        return , @($output | Where-Object { $_ -is [System.Management.Automation.WarningRecord] } | ForEach-Object { $_.Message })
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

    function New-PlainError {
        param([string]$Message = 'boom', [System.Exception]$Exception)
        if ($null -eq $Exception) { $Exception = [System.Exception]::new($Message) }
        return [System.Management.Automation.ErrorRecord]::new($Exception, 'PlainError', [System.Management.Automation.ErrorCategory]::NotSpecified, $null)
    }

    function New-NetworkError {
        $ex = [System.Net.WebException]::new("The remote name could not be resolved: 'tfs.test.invalid'", [System.Net.WebExceptionStatus]::NameResolutionFailure)
        return [System.Management.Automation.ErrorRecord]::new($ex, 'WebCmdletWebResponseException', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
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
        param([string]$ConfigBody = $script:ValidConfig)
        $null = Import-TfsUnderTest -ConfigBody $ConfigBody
        Register-WebMock
    }

    # Mirrors the structure of a real work item response, including URLs that contain the host.
    function New-WorkItem {
        param([int]$Id, [string]$Type = 'Task', [string]$State = 'Active', [string]$Title = 'A title', [hashtable]$ExtraFields = @{}, $Relations = $null)
        $fields = [ordered]@{
            'System.Id' = $Id; 'System.WorkItemType' = $Type; 'System.State' = $State; 'System.Title' = $Title
            'System.AreaPath' = 'Proj\Area'; 'System.IterationPath' = 'Proj\Sprint 1'; 'System.Tags' = 'a; b'
            'System.ChangedDate' = '2026-11-02T13:05:09.123Z'; 'System.Rev' = 3
        }
        foreach ($k in $ExtraFields.Keys) { $fields[$k] = $ExtraFields[$k] }
        $item = [ordered]@{ id = $Id; rev = 3; fields = $fields; url = "$($script:TBase)/_apis/wit/workItems/$Id" }
        if ($null -ne $Relations) { $item.relations = $Relations }
        return $item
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
    Remove-Variable -Name TfsTestRoutes, TfsTestCalls, TfsTestGets, TfsTestWrites -Scope Global -ErrorAction SilentlyContinue
    Remove-Module Boards -Force -ErrorAction SilentlyContinue
    Remove-Module Tfs -Force -ErrorAction SilentlyContinue
    Remove-Item env:CLAUDE_TFS_CONFIG -ErrorAction SilentlyContinue
}

Describe 'Static checks' {
    It 'PSScriptAnalyzer reports zero findings with the 5.1 compatibility settings' {
        $findings = @(Invoke-ScriptAnalyzer -Path $script:ScriptsDir -Recurse -Settings $script:SettingsFile)
        ($findings | ForEach-Object { "$($_.RuleName) $($_.ScriptName):$($_.Line) $($_.Message)" }) | Should -BeNullOrEmpty
    }

    It 'ships Boards.psm1 as UTF-8 BOM, CRLF and ASCII-only' {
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

    It 'has no domain-like text in code lines (the script travels by mail)' {
        $pattern = '\w\.(name|id|page|zip|new|app|dev|io|md|sh|to|is|in|me|co|info|net|com|org)\b'
        $hits = @(Get-Content -LiteralPath $script:ModuleSrc | Where-Object { $_ -notmatch '^\s*#' -and $_ -match $pattern })
        $hits | Should -BeNullOrEmpty
    }

    It 'exports exactly the 5 documented functions and nothing else' {
        $null = Import-TfsUnderTest
        $m = Get-Module Boards
        @($m.ExportedFunctions.Keys | Sort-Object) | Should -Be @('Get-TfsItem', 'Get-TfsMyItems', 'Get-TfsTree', 'New-TfsItem', 'Set-TfsItem')
        @($m.ExportedVariables.Keys) | Should -BeNullOrEmpty
        @($m.ExportedAliases.Keys) | Should -BeNullOrEmpty
    }
}


Describe 'Get-TfsMyItems' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    BeforeAll {
        function Add-BatchRoute {
            # Answers like the server: unordered (reversed) items for the requested ids.
            Add-Route -Like 'POST */_apis/wit/workitemsbatch?*' -Handler {
                param($Uri, $Method, $Body)
                $ids = @((ConvertFrom-Json $Body).ids)
                [array]::Reverse($ids)
                New-WebResponse (ConvertTo-Json -InputObject @{ count = $ids.Count; value = @($ids | ForEach-Object { New-WorkItem -Id $_ -Type 'Bug' -State 'Active' -Title "Item $_" }) } -Depth 20 -Compress)
            }
        }
    }

    It 'queries non-closed items assigned to @Me with the default top and the project from config' {
        Add-Route -Like 'POST *wiql*' -Json @{ workItems = @(@{ id = 5; url = "$($script:TBase)/_apis/wit/workItems/5" }) }
        Add-BatchRoute
        $null = Get-TfsMyItems
        $wiql = $global:TfsTestCalls[0]
        $wiql.Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/Proj/_apis/wit/wiql?$top=20&api-version=6.0'
        $q = (ConvertFrom-Json $wiql.Body).query
        $q | Should -Match ([regex]::Escape('[System.TeamProject] = @project'))
        $q | Should -Match ([regex]::Escape('[System.AssignedTo] = @Me'))
        $q | Should -Match ([regex]::Escape("[System.State] NOT IN ('Closed','Done','Removed')"))
        $q | Should -Match ([regex]::Escape('ORDER BY [System.ChangedDate] DESC') + '$')
    }

    It 'returns Id, Type, State and Title only, in WIQL order even when the batch answer is reordered' {
        Add-Route -Like 'POST *wiql*' -Json @{ workItems = @(@{ id = 30 }, @{ id = 10 }, @{ id = 20 }) }
        Add-BatchRoute
        $r = @(Get-TfsMyItems)
        @($r.Id) | Should -Be @(30, 10, 20)
        $r[0].PSObject.Properties.Name | Should -Be @('Id', 'Type', 'State', 'Title')
        $r[0].Title | Should -Be 'Item 30'
        $r[0].Type | Should -Be 'Bug'
        Assert-NoHost $r
    }

    It 'asks the batch endpoint for exactly the four fields' {
        Add-Route -Like 'POST *wiql*' -Json @{ workItems = @(@{ id = 1 }) }
        Add-BatchRoute
        $null = Get-TfsMyItems
        $batch = $global:TfsTestCalls[1]
        $batch.Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/_apis/wit/workitemsbatch?api-version=6.0'
        (ConvertFrom-Json $batch.Body).fields | Should -Be @('System.Id', 'System.WorkItemType', 'System.State', 'System.Title')
    }

    It 'sends a flat ids array to the batch endpoint, also for a single id (never nested)' {
        Add-Route -Like 'POST *wiql*' -Json @{ workItems = @(@{ id = 5 }) }
        Add-BatchRoute
        $null = Get-TfsMyItems
        $body = $global:TfsTestCalls[1].Body
        $body | Should -Match '"ids":\[5\]'
        $body | Should -Not -Match '\[\['
        @((ConvertFrom-Json $body).ids).Count | Should -Be 1
        (ConvertFrom-Json $body).ids | Should -BeOfType [long]
    }

    It 'makes no batch call and returns nothing when the query finds no items' {
        Add-Route -Like 'POST *wiql*' -Json @{ workItems = @() }
        @(Get-TfsMyItems).Count | Should -Be 0
        $global:TfsTestCalls.Count | Should -Be 1
    }

    It 'caps -Top at MaxTop with a warning and sends the capped value' {
        Add-Route -Like 'POST *wiql*' -Json @{ workItems = @() }
        $null = Get-TfsMyItems -Top 999 -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Be 'Top capped at 200'
        $global:TfsTestCalls[0].Uri | Should -BeLike '*wiql?$top=200&*'
    }
}

Describe 'Get-TfsMyItems configuration wiring' {
    BeforeAll { Initialize-TfsTest -ConfigBody "@{ CollectionUrl = '$($script:TBase)'; Project = 'Proj'; MaxTop = 300; ClosedStates = @('Done', `"It's`") }" }
    BeforeEach { Reset-TfsRoutes }

    It 'doubles single quotes in configured closed states' {
        Add-Route -Like 'POST *wiql*' -Json @{ workItems = @() }
        $null = Get-TfsMyItems
        (ConvertFrom-Json $global:TfsTestCalls[0].Body).query | Should -BeLike "*NOT IN ('Done','It''s')*"
    }

    It 'splits 250 ids into batch calls of at most 200 and keeps every item' {
        Add-Route -Like 'POST *wiql*' -Json @{ workItems = @(1..250 | ForEach-Object { @{ id = $_ } }) }
        Add-Route -Like 'POST */_apis/wit/workitemsbatch?*' -Handler {
            param($Uri, $Method, $Body)
            $ids = @((ConvertFrom-Json $Body).ids)
            New-WebResponse (ConvertTo-Json -InputObject @{ count = $ids.Count; value = @($ids | ForEach-Object { New-WorkItem -Id $_ }) } -Depth 20 -Compress)
        }
        $r = @(Get-TfsMyItems -Top 250)
        $batches = @($global:TfsTestCalls | Where-Object { $_.Uri -like '*workitemsbatch*' })
        $batches.Count | Should -Be 2
        @((ConvertFrom-Json $batches[0].Body).ids).Count | Should -Be 200
        @((ConvertFrom-Json $batches[1].Body).ids).Count | Should -Be 50
        $r.Count | Should -Be 250
        $r[249].Id | Should -Be 250
    }
}

Describe 'Get-TfsItem' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    It 'reads the default fields with ?fields= and returns the documented properties' {
        Add-Route -Like 'GET *workitems/42?*' -Json (New-WorkItem -Id 42 -Type 'User Story' -State 'New' -Title $script:Hebrew)
        $r = Get-TfsItem -Id 42
        $global:TfsTestCalls[0].Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/_apis/wit/workitems/42?fields=System.WorkItemType,System.State,System.Title,System.AreaPath,System.IterationPath,System.Tags,System.ChangedDate,System.Rev&api-version=6.0'
        $r.PSObject.Properties.Name | Should -Be @('Id', 'Type', 'State', 'Title', 'AreaPath', 'IterationPath', 'Tags', 'Changed', 'Rev')
        $r.Id | Should -Be 42
        $r.Type | Should -Be 'User Story'
        $r.Title | Should -Be $script:Hebrew
        $r.AreaPath | Should -Be 'Proj\Area'
        $r.Tags | Should -Be 'a; b'
        $r.Changed | Should -Be '2026-11-02 13:05'
        $r.Rev | Should -Be 3
        Assert-NoHost $r
    }

    It 'adds requested -Fields to the URL and the output, using displayName for identity values' {
        $extra = @{ 'System.AssignedTo' = @{ displayName = 'Dana Levi'; uniqueName = 'dana@example.invalid'; url = "$($script:TBase)/x" }; 'Custom.Size' = 5 }
        Add-Route -Like 'GET *workitems/7?*' -Json (New-WorkItem -Id 7 -ExtraFields $extra)
        $r = Get-TfsItem -Id 7 -Fields 'System.AssignedTo', 'Custom.Size'
        $global:TfsTestCalls[0].Uri | Should -BeLike '*System.Rev,System.AssignedTo,Custom.Size&api-version=6.0'
        $r.'System.AssignedTo' | Should -Be 'Dana Levi'
        $r.'Custom.Size' | Should -Be 5
        (ConvertTo-Json -InputObject $r) | Should -Not -Match 'example\.invalid'
    }

    It 'with -Links uses ?$expand=relations and never fields=, and parses relations without URLs' {
        $rels = @(
            @{ rel = 'System.LinkTypes.Hierarchy-Reverse'; url = "$($script:TBase)/_apis/wit/workItems/100"; attributes = @{ name = 'Parent' } }
            @{ rel = 'System.LinkTypes.Hierarchy-Forward'; url = "$($script:TBase)/_apis/wit/workItems/101"; attributes = @{ name = 'Child' } }
            @{ rel = 'ArtifactLink'; url = 'vstfs:///Git/Commit/aaaa1111%2fbbbb2222%2f0123456789abcdef0123456789abcdef01234567'; attributes = @{ name = 'Fixed in Commit' } }
            @{ rel = 'ArtifactLink'; url = 'vstfs:///Git/PullRequestId/aaaa1111%2fbbbb2222%2f77'; attributes = @{ name = 'Pull Request' } }
            @{ rel = 'Hyperlink'; url = 'https://tfs.test.invalid/wiki/page'; attributes = @{ name = 'Hyperlink' } }
        )
        Add-Route -Like 'GET *workitems/42?*' -Json (New-WorkItem -Id 42 -Relations $rels)
        $r = Get-TfsItem -Id 42 -Links
        $global:TfsTestCalls[0].Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/_apis/wit/workitems/42?$expand=relations&api-version=6.0'
        $global:TfsTestCalls[0].Uri | Should -Not -BeLike '*fields=*'
        $rel = @($r.Relations)
        $rel.Count | Should -Be 5
        $rel[0].PSObject.Properties.Name | Should -Be @('Rel', 'TargetId', 'Target', 'Name')
        $rel[0].Rel | Should -Be 'System.LinkTypes.Hierarchy-Reverse'
        $rel[0].TargetId | Should -Be 100
        $rel[0].TargetId | Should -BeOfType [int]
        $rel[0].Name | Should -Be 'Parent'
        $rel[1].TargetId | Should -Be 101
        $rel[2].Target | Should -Be 'Git/Commit'
        $rel[2].TargetId | Should -Be '0123456789abcdef0123456789abcdef01234567'
        $rel[3].Target | Should -Be 'Git/PullRequestId'
        $rel[3].TargetId | Should -Be '77'
        $rel[4].Target | Should -Be 'Hyperlink'
        $rel[4].TargetId | Should -BeNullOrEmpty
        Assert-NoHost $r
    }

    It 'returns an empty Relations array for an item without relations' {
        Add-Route -Like 'GET *workitems/8?*' -Json (New-WorkItem -Id 8)
        $r = Get-TfsItem -Id 8 -Links
        @($r.Relations).Count | Should -Be 0
        $r.PSObject.Properties.Name | Should -Contain 'Relations'
    }

    It 'lets a 404 propagate with its status code' {
        Add-Route -Like 'GET *' -ErrorRecord (New-HttpError 404 'gone')
        $err = { Get-TfsItem -Id 9 } | Should -Throw -PassThru
        $err.Exception.Data['StatusCode'] | Should -Be 404
    }
}

Describe 'Get-TfsTree' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    BeforeAll {
        function New-RelationFixture {
            # root 100; 101 and 102 under it; 103 under 101; 104 under 103
            param([switch]$ChildBeforeParent)
            $rel = { param($parent, $child) @{ rel = 'System.LinkTypes.Hierarchy-Forward'; source = @{ id = $parent; url = "$($script:TBase)/x" }; target = @{ id = $child; url = "$($script:TBase)/y" } } }
            $list = @(
                @{ rel = $null; source = $null; target = @{ id = 100; url = "$($script:TBase)/r" } }
                (& $rel 100 101)
                (& $rel 100 102)
            )
            if ($ChildBeforeParent) { $list += @((& $rel 103 104), (& $rel 101 103)) }
            else { $list += @((& $rel 101 103), (& $rel 103 104)) }
            @{ workItemRelations = $list }
        }
        function Add-TreeBatchRoute {
            $global:TfsTestStates = @{ 100 = 'Active'; 101 = 'Active'; 102 = 'New'; 103 = 'New'; 104 = 'Closed' }
            Add-Route -Like 'POST */_apis/wit/workitemsbatch[?]*' -Handler {
                param($Uri, $Method, $Body)
                $ids = @((ConvertFrom-Json $Body).ids)
                New-WebResponse (ConvertTo-Json -InputObject @{ value = @($ids | ForEach-Object { New-WorkItem -Id $_ -Type 'Task' -State $global:TfsTestStates[[int]$_] -Title "Item $_" }) } -Depth 20 -Compress)
            }
        }
    }
    AfterAll { Remove-Variable -Name TfsTestStates -Scope Global -ErrorAction SilentlyContinue }

    It 'runs a recursive WorkItemLinks query with an integer id and the Hierarchy-Forward link type' {
        Add-Route -Like 'POST *wiql*' -Json (New-RelationFixture)
        Add-TreeBatchRoute
        $null = Get-TfsTree -Id 100
        $wiql = $global:TfsTestCalls[0]
        $wiql.Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/Proj/_apis/wit/wiql?$top=20&api-version=6.0'
        $q = (ConvertFrom-Json $wiql.Body).query
        $q | Should -Match 'FROM WorkItemLinks WHERE'
        $q | Should -Match ([regex]::Escape('[Source].[System.Id] = 100 AND'))
        $q | Should -Match ([regex]::Escape("[System.Links.LinkType] = 'System.LinkTypes.Hierarchy-Forward'"))
        $q | Should -Match ([regex]::Escape('MODE (Recursive)') + '$')
    }

    It 'returns Id, ParentId, Level, Type, State, Title rows with the root at level 0' {
        Add-Route -Like 'POST *wiql*' -Json (New-RelationFixture)
        Add-TreeBatchRoute
        $r = @(Get-TfsTree -Id 100)
        @($r.Id) | Should -Be @(100, 101, 102, 103, 104)
        $r[0].PSObject.Properties.Name | Should -Be @('Id', 'ParentId', 'Level', 'Type', 'State', 'Title')
        $r[0].ParentId | Should -BeNullOrEmpty
        @($r.Level) | Should -Be @(0, 1, 1, 2, 3)
        @($r.ParentId[1..4]) | Should -Be @(100, 100, 101, 103)
        $r[4].State | Should -Be 'Closed'
        $r[4].Title | Should -Be 'Item 104'
        Assert-NoHost $r
    }

    It 'computes levels correctly even when the server lists a child before its parent' {
        Add-Route -Like 'POST *wiql*' -Json (New-RelationFixture -ChildBeforeParent)
        Add-TreeBatchRoute
        $r = @(Get-TfsTree -Id 100)
        ($r | Where-Object { $_.Id -eq 104 }).Level | Should -Be 3
        ($r | Where-Object { $_.Id -eq 103 }).Level | Should -Be 2
    }

    It '-Depth 1 keeps only the root and its direct children and fetches only those ids' {
        Add-Route -Like 'POST *wiql*' -Json (New-RelationFixture)
        Add-TreeBatchRoute
        $r = @(Get-TfsTree -Id 100 -Depth 1)
        @($r.Id) | Should -Be @(100, 101, 102)
        @((ConvertFrom-Json $global:TfsTestCalls[1].Body).ids) | Should -Be @(100, 101, 102)
    }

    It '-Top limits the rows and is sent as the WIQL top' {
        Add-Route -Like 'POST *wiql*' -Json (New-RelationFixture)
        Add-TreeBatchRoute
        @(Get-TfsTree -Id 100 -Top 2).Count | Should -Be 2
        $global:TfsTestCalls[0].Uri | Should -BeLike '*wiql?$top=2&*'
    }

    It '-Summary returns the total and the counts by state, largest first' {
        Add-Route -Like 'POST *wiql*' -Json (New-RelationFixture)
        Add-TreeBatchRoute
        $r = Get-TfsTree -Id 100 -Summary
        $r.PSObject.Properties.Name | Should -Be @('Total', 'ByState')
        $r.Total | Should -Be 5
        @($r.ByState | ForEach-Object { "$($_.State)=$($_.Count)" }) | Should -Be @('Active=2', 'New=2', 'Closed=1')
    }

    It 'rejects an id that is not a positive integer before any web call' {
        { Get-TfsTree -Id 'Proj\5' } | Should -Throw
        { Get-TfsTree -Id 0 } | Should -Throw
        $global:TfsTestCalls.Count | Should -Be 0
    }

    It 'returns nothing and makes no batch call when the query returns no relations' {
        Add-Route -Like 'POST *wiql*' -Json @{ workItemRelations = @() }
        @(Get-TfsTree -Id 100).Count | Should -Be 0
        $global:TfsTestCalls.Count | Should -Be 1
    }
}


Describe 'New-TfsItem' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    BeforeAll {
        $script:ParentRel = @(@{ rel = 'System.LinkTypes.Hierarchy-Reverse'; url = "$($script:TBase)/_apis/wit/workItems/55"; attributes = @{ name = 'Parent' } })
    }

    It 'by default only validates: one validateOnly POST with json-patch ops, and nothing is created' {
        Add-Route -Like 'POST *' -Json @{ id = 0; fields = @{} }
        $r = New-TfsItem -Type 'User Story' -Title $script:Hebrew -Fields @{ 'Microsoft.VSTS.Common.Priority' = 2; 'System.Description' = 'd' }
        $global:TfsTestCalls.Count | Should -Be 1
        $c = $global:TfsTestCalls[0]
        $c.Method | Should -Be 'POST'
        $c.Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/Proj/_apis/wit/workitems/$User%20Story?validateOnly=true&api-version=6.0'
        $c.ContentType | Should -Be 'application/json-patch+json; charset=utf-8'
        $c.Body | Should -Be ('[{"op":"add","path":"/fields/System.Title","value":"' + $script:Hebrew + '"},{"op":"add","path":"/fields/Microsoft.VSTS.Common.Priority","value":2},{"op":"add","path":"/fields/System.Description","value":"d"}]')
        $r.PSObject.Properties.Name | Should -Be @('Mode', 'Action', 'Target', 'ParentId', 'Changes', 'Validated', 'Note')
        $r.Mode | Should -Be 'DryRun'
        $r.Action | Should -Be 'Create'
        $r.Target | Should -Be 'new User Story'
        $r.Validated | Should -BeTrue
        $r.Note | Should -BeLike 'Nothing saved*-Commit*'
        @($r.Changes.Field) | Should -Be @('System.Title', 'Microsoft.VSTS.Common.Priority', 'System.Description')
        $r.Changes[0].PSObject.Properties.Name | Should -Be @('Field', 'Old', 'New')
        $r.Changes[0].Old | Should -BeNullOrEmpty
        $r.Changes[0].New | Should -Be $script:Hebrew
        Assert-NoHost $r
    }

    It 'adds the parent as a Hierarchy-Reverse relation built from the configured base' {
        Add-Route -Like 'POST *' -Json @{ id = 0 }
        $r = New-TfsItem -Type Task -Title 'T' -ParentId 55
        $ops = (ConvertFrom-Json $global:TfsTestCalls[0].Body)
        $ops[1].op | Should -Be 'add'
        $ops[1].path | Should -Be '/relations/-'
        $ops[1].value.rel | Should -Be 'System.LinkTypes.Hierarchy-Reverse'
        $ops[1].value.url | Should -Be 'https://tfs.test.invalid/tfs/Coll/_apis/wit/workItems/55'
        $r.ParentId | Should -Be 55
        Assert-NoHost $r
    }

    It 'with -Commit validates, creates, then re-reads and returns what is stored' {
        Add-Route -Like 'POST *validateOnly=true*' -Json @{ id = 0 }
        Add-Route -Like 'POST */workitems/$Task[?]api-version=6.0' -Json (New-WorkItem -Id 901)
        Add-Route -Like 'GET */workitems/901[?]*' -Json (New-WorkItem -Id 901 -Type 'Task' -Title 'T' -ExtraFields @{ 'Microsoft.VSTS.Common.Priority' = 2 })
        $r = New-TfsItem -Type Task -Title 'T' -Fields @{ 'Microsoft.VSTS.Common.Priority' = 2 } -Commit
        @($global:TfsTestCalls | ForEach-Object { $_.Method }) | Should -Be @('POST', 'POST', 'GET')
        $global:TfsTestCalls[0].Uri | Should -BeLike '*validateOnly=true*'
        $global:TfsTestCalls[1].Uri | Should -Not -BeLike '*validateOnly*'
        $global:TfsTestCalls[2].Uri | Should -BeLike '*workitems/901?fields=*Microsoft.VSTS.Common.Priority*'
        $r.PSObject.Properties.Name | Should -Be @('Mode', 'Id', 'Type', 'State', 'Title', 'Stored', 'ParentId')
        $r.Mode | Should -Be 'Committed'
        $r.Id | Should -Be 901
        $r.Title | Should -Be 'T'
        $r.Stored.'Microsoft.VSTS.Common.Priority' | Should -Be 2
        $r.Stored.'System.Title' | Should -Be 'T'
        $r.ParentId | Should -BeNullOrEmpty
        Assert-NoHost $r
    }

    It 'with -Commit and a parent re-reads with relations and reports the stored parent' {
        Add-Route -Like 'POST *validateOnly=true*' -Json @{ id = 0 }
        Add-Route -Like 'POST */workitems/$Task[?]api-version=6.0' -Json (New-WorkItem -Id 902)
        Add-Route -Like 'GET */workitems/902[?]*' -Json (New-WorkItem -Id 902 -Relations $script:ParentRel)
        $r = New-TfsItem -Type Task -Title 'A title' -ParentId 55 -Commit
        $global:TfsTestCalls[2].Uri | Should -BeLike '*workitems/902?$expand=relations&*'
        $r.ParentId | Should -Be 55
    }

    It '-Commit -WhatIf validates but never makes the creating POST' {
        Add-Route -Like 'POST *validateOnly=true*' -Json @{ id = 0 }
        $r = New-TfsItem -Type Task -Title 'T' -Commit -WhatIf
        @($global:TfsTestCalls | Where-Object { $_.Method -eq 'POST' -and $_.Uri -notlike '*validateOnly*' }).Count | Should -Be 0
        $global:TfsTestCalls.Count | Should -Be 1
        $r.Mode | Should -Be 'DryRun'
    }

    It 'throws the server reason when validation fails and never sends the creating POST' {
        Add-Route -Like 'POST *' -ErrorRecord (New-HttpError 400 'TF401320: Rule Error for field Title')
        $err = { New-TfsItem -Type Task -Title 'T' -Commit } | Should -Throw -PassThru
        $err.Exception.Message | Should -BeLike 'HTTP 400 POST *validateOnly=true* :: TF401320*'
        $global:TfsTestCalls.Count | Should -Be 1
    }

    It 'rejects a field list that repeats the title or has a null value, before any web call' {
        { New-TfsItem -Type Task -Title 'T' -Fields @{ 'System.Title' = 'x' } } | Should -Throw '*System.Title*'
        { New-TfsItem -Type Task -Title 'T' -Fields @{ 'Custom.X' = $null } } | Should -Throw '*Custom.X*'
        $global:TfsTestCalls.Count | Should -Be 0
    }

    It 'requires a non-empty title' {
        { New-TfsItem -Type Task -Title '' } | Should -Throw
    }
}

Describe 'Set-TfsItem' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    BeforeAll {
        function Add-CurrentItemRoute {
            Add-Route -Like 'GET */_apis/wit/workitems/5[?]*' -Json (New-WorkItem -Id 5 -Title 'Old title' -ExtraFields @{ 'Microsoft.VSTS.Common.Priority' = 2; 'Custom.Note' = 'n'; 'System.Tags' = 'a; b' })
        }
    }

    It 'by default reads the item and only validates: GET then one validateOnly PATCH' {
        Add-CurrentItemRoute
        Add-Route -Like 'PATCH *' -Json (New-WorkItem -Id 5)
        $r = Set-TfsItem -Id 5 -Fields @{ 'System.Title' = 'New title'; 'Microsoft.VSTS.Common.Priority' = 3 }
        @($global:TfsTestCalls | ForEach-Object { $_.Method }) | Should -Be @('GET', 'PATCH')
        $global:TfsTestCalls[0].Uri | Should -BeLike '*workitems/5?fields=*System.Rev*Microsoft.VSTS.Common.Priority*'
        $patch = $global:TfsTestCalls[1]
        $patch.Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/_apis/wit/workitems/5?validateOnly=true&api-version=6.0'
        $patch.ContentType | Should -Be 'application/json-patch+json; charset=utf-8'
        $patch.Body | Should -Be '[{"op":"add","path":"/fields/Microsoft.VSTS.Common.Priority","value":3},{"op":"add","path":"/fields/System.Title","value":"New title"}]'
        $r.PSObject.Properties.Name | Should -Be @('Mode', 'Action', 'Target', 'Rev', 'Changes', 'Validated', 'Note')
        $r.Mode | Should -Be 'DryRun'
        $r.Action | Should -Be 'Update'
        $r.Target | Should -Be 'workitem 5: Old title'
        $r.Rev | Should -Be 3
        $r.Validated | Should -BeTrue
        $title = $r.Changes | Where-Object { $_.Field -eq 'System.Title' }
        $title.Old | Should -Be 'Old title'
        $title.New | Should -Be 'New title'
        $prio = $r.Changes | Where-Object { $_.Field -eq 'Microsoft.VSTS.Common.Priority' }
        $prio.Old | Should -Be 2
        $prio.New | Should -Be 3
        Assert-NoHost $r
    }

    It 'turns a $null value into a remove operation' {
        Add-CurrentItemRoute
        Add-Route -Like 'PATCH *' -Json (New-WorkItem -Id 5)
        $r = Set-TfsItem -Id 5 -Fields @{ 'Custom.Note' = $null }
        $global:TfsTestCalls[1].Body | Should -Be '[{"op":"remove","path":"/fields/Custom.Note"}]'
        $r.Changes[0].Old | Should -Be 'n'
        $r.Changes[0].New | Should -BeNullOrEmpty
    }

    It 'merges -AddTag into the current tags without duplicates (case-insensitive) and joins with "; "' {
        Add-CurrentItemRoute
        Add-Route -Like 'PATCH *' -Json (New-WorkItem -Id 5)
        $r = Set-TfsItem -Id 5 -AddTag 'B', 'c'
        $global:TfsTestCalls[1].Body | Should -Be '[{"op":"add","path":"/fields/System.Tags","value":"a; b; c"}]'
        $r.Changes[0].Old | Should -Be 'a; b'
        $r.Changes[0].New | Should -Be 'a; b; c'
    }

    It 'says in the note that System.Tags in -Fields replaces the whole string' {
        Add-CurrentItemRoute
        Add-Route -Like 'PATCH *' -Json (New-WorkItem -Id 5)
        $r = Set-TfsItem -Id 5 -Fields @{ 'System.Tags' = 'only' }
        $r.Note | Should -BeLike '*System.Tags*replaces*'
        $global:TfsTestCalls[1].Body | Should -Be '[{"op":"add","path":"/fields/System.Tags","value":"only"}]'
    }

    It 'refuses -AddTag together with System.Tags in -Fields, and a call with nothing to change' {
        { Set-TfsItem -Id 5 -AddTag x -Fields @{ 'System.Tags' = 'y' } } | Should -Throw '*System.Tags*'
        { Set-TfsItem -Id 5 } | Should -Throw '*Nothing to change*'
        $global:TfsTestCalls.Count | Should -Be 0
    }

    It 'puts a test /rev operation first with -ExpectedRev' {
        Add-CurrentItemRoute
        Add-Route -Like 'PATCH *' -Json (New-WorkItem -Id 5)
        $null = Set-TfsItem -Id 5 -Fields @{ 'System.Title' = 'x' } -ExpectedRev 3
        $global:TfsTestCalls[1].Body | Should -Be '[{"op":"test","path":"/rev","value":3},{"op":"add","path":"/fields/System.Title","value":"x"}]'
    }

    It 'with -Commit validates, patches for real, re-reads, and reports stored values with a per-field match' {
        $global:TfsTestGets = 0
        Add-Route -Like 'GET */_apis/wit/workitems/5[?]*' -Handler {
            param($Uri, $Method, $Body)
            $global:TfsTestGets++
            if ($global:TfsTestGets -eq 1) { return New-WebResponse (ConvertTo-Json -Depth 20 -Compress -InputObject (New-WorkItem -Id 5 -Title 'Old title' -ExtraFields @{ 'Microsoft.VSTS.Common.Priority' = 2 })) }
            # After the write the server stored the title as asked but normalised the priority differently.
            return New-WebResponse (ConvertTo-Json -Depth 20 -Compress -InputObject (New-WorkItem -Id 5 -Title 'New title' -ExtraFields @{ 'Microsoft.VSTS.Common.Priority' = 9 }))
        }
        Add-Route -Like 'PATCH *' -Json (New-WorkItem -Id 5)
        $r = Set-TfsItem -Id 5 -Fields @{ 'System.Title' = 'New title'; 'Microsoft.VSTS.Common.Priority' = 3 } -Commit
        @($global:TfsTestCalls | ForEach-Object { $_.Method }) | Should -Be @('GET', 'PATCH', 'PATCH', 'GET')
        $global:TfsTestCalls[1].Uri | Should -BeLike '*validateOnly=true*'
        $global:TfsTestCalls[2].Uri | Should -Be 'https://tfs.test.invalid/tfs/Coll/_apis/wit/workitems/5?api-version=6.0'
        $r.Mode | Should -Be 'Committed'
        $title = $r.Changes | Where-Object { $_.Field -eq 'System.Title' }
        $title.PSObject.Properties.Name | Should -Be @('Field', 'Old', 'New', 'Stored', 'Match')
        $title.Stored | Should -Be 'New title'
        $title.Match | Should -BeTrue
        $prio = $r.Changes | Where-Object { $_.Field -eq 'Microsoft.VSTS.Common.Priority' }
        $prio.Stored | Should -Be 9
        $prio.Match | Should -BeFalse
    }

    It '-Commit -WhatIf makes no real PATCH' {
        Add-CurrentItemRoute
        Add-Route -Like 'PATCH *validateOnly=true*' -Json (New-WorkItem -Id 5)
        $r = Set-TfsItem -Id 5 -Fields @{ 'System.Title' = 'x' } -Commit -WhatIf
        @($global:TfsTestCalls | Where-Object { $_.Method -eq 'PATCH' -and $_.Uri -notlike '*validateOnly*' }).Count | Should -Be 0
        $r.Mode | Should -Be 'DryRun'
    }

    It 'sends no PATCH and reports NoChange when every tag is already present' {
        Add-CurrentItemRoute
        $r = Set-TfsItem -Id 5 -AddTag 'a', 'B' -Commit
        $r.Mode | Should -Be 'NoChange'
        @($global:TfsTestCalls | Where-Object { $_.Method -eq 'PATCH' }).Count | Should -Be 0
    }

    It 'throws the server reason on a failed validation and stops before the real PATCH' {
        Add-CurrentItemRoute
        Add-Route -Like 'PATCH *' -ErrorRecord (New-HttpError 409 'TF401028: The updated rev does not match')
        $err = { Set-TfsItem -Id 5 -Fields @{ 'System.Title' = 'x' } -ExpectedRev 1 -Commit } | Should -Throw -PassThru
        $err.Exception.Data['StatusCode'] | Should -Be 409
        @($global:TfsTestCalls | Where-Object { $_.Method -eq 'PATCH' }).Count | Should -Be 1
    }
}


Describe 'Write failures' {
    BeforeAll { Initialize-TfsTest }
    BeforeEach { Reset-TfsRoutes }

    It 'New-TfsItem dry run throws when validation fails (no -Commit needed)' {
        Add-Route -Like 'POST *' -ErrorRecord (New-HttpError 400 'TF401320: Rule Error')
        $err = { New-TfsItem -Type Task -Title 'T' } | Should -Throw -PassThru
        $err.Exception.Data['StatusCode'] | Should -Be 400
        $global:TfsTestCalls.Count | Should -Be 1
    }

    It 'New-TfsItem -Commit propagates a failing real write after a passing validation and returns no Committed object' {
        $global:TfsTestWrites = 0
        Add-Route -Like 'POST *' -Handler {
            param($Uri, $Method, $Body)
            $global:TfsTestWrites++
            if ($global:TfsTestWrites -eq 1) { return New-WebResponse '{"id":0}' }
            return (New-HttpError 500 'server broke')
        }
        $r = $null
        $err = { $r = New-TfsItem -Type Task -Title 'T' -Commit } | Should -Throw -PassThru
        $err.Exception.Data['StatusCode'] | Should -Be 500
        $r | Should -BeNullOrEmpty
        @($global:TfsTestCalls | Where-Object { $_.Method -eq 'GET' }).Count | Should -Be 0
    }

    It 'Set-TfsItem -Commit propagates a failing real PATCH after a passing validation and returns no Committed object' {
        $global:TfsTestWrites = 0
        Add-Route -Like 'GET */_apis/wit/workitems/5[?]*' -Json (New-WorkItem -Id 5)
        Add-Route -Like 'PATCH *' -Handler {
            param($Uri, $Method, $Body)
            $global:TfsTestWrites++
            if ($global:TfsTestWrites -eq 1) { return New-WebResponse '{"id":5}' }
            return (New-HttpError 500 'server broke')
        }
        $r = $null
        $err = { $r = Set-TfsItem -Id 5 -Fields @{ 'System.Title' = 'x' } -Commit } | Should -Throw -PassThru
        $err.Exception.Data['StatusCode'] | Should -Be 500
        $r | Should -BeNullOrEmpty
        @($global:TfsTestCalls | Where-Object { $_.Method -eq 'GET' }).Count | Should -Be 1
    }

    It 'New-TfsItem -Commit -WhatIf says WhatIf, not "re-run with -Commit"' {
        Add-Route -Like 'POST *' -Json @{ id = 0 }
        $r = New-TfsItem -Type Task -Title 'T' -Commit -WhatIf
        $r.Note | Should -BeLike '*WhatIf*'
        $r.Note | Should -Not -BeLike '*Re-run with -Commit*'
    }

    It 'Set-TfsItem -Commit -WhatIf says WhatIf, not "re-run with -Commit"' {
        Add-Route -Like 'GET *' -Json (New-WorkItem -Id 5)
        Add-Route -Like 'PATCH *' -Json (New-WorkItem -Id 5)
        $r = Set-TfsItem -Id 5 -Fields @{ 'System.Title' = 'x' } -Commit -WhatIf
        $r.Note | Should -BeLike '*WhatIf*'
        $r.Note | Should -Not -BeLike '*Re-run with -Commit*'
    }
}
