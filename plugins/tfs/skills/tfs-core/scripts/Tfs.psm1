# Tfs.psm1 (tfs-core): shared base of the TFS skills. Read-mostly REST access to the internal Azure DevOps Server (TFS 2020, API 6.0) for Windows PowerShell 5.1.
# Used by tfs-boards, tfs-git, tfs-builds, tfs-wiki, tfs-wiki-index and tfs-code-search: config, Invoke-Tfs, helpers, secret hiding, error info, Test-TfsSetup.
# The shared config (one file for every TFS skill) lives OUTSIDE the skill folders, in %USERPROFILE%\.claude\tfs-config.psd1,
# so replacing a skill folder never overwrites the real server values. $env:CLAUDE_TFS_CONFIG (a full path) overrides it.
# Topic modules cannot read this module's script variables: they call Get-TfsContext (Base, Proj, FieldId) and Get-TfsSetting.

$script:ConfigFileName = 'tfs-config.psd1'
$script:ConfigFileShown = '~\.claude\tfs-config.psd1'
$script:ConfigPath = $null
$script:Defaults = @{
    DefaultTop                 = 20
    MaxTop                     = 200
    LogTailLines               = 40
    MaxLogTailLines            = 200
    ClosedStates               = @('Closed', 'Done', 'Removed')
    SummaryHours               = 24
    DeployedDefaultDefinitions = 3
    DeployedMaxDefinitions     = 10
    TimeoutSec                 = 100
    # tfs-wiki / tfs-wiki-index: the team's shared index folder.
    WikiIndexRoot              = 'M:\ClaudeWikiIndex'
    # tfs-code-search: the local code snapshot folder; empty means %LOCALAPPDATA%\ClaudeCodeSearch.
    CodeCacheRoot              = ''
}
$script:PathKeys = @('WikiIndexRoot', 'CodeCacheRoot')
$script:NumericKeys = @('DefaultTop', 'MaxTop', 'LogTailLines', 'MaxLogTailLines', 'SummaryHours', 'DeployedDefaultDefinitions', 'DeployedMaxDefinitions', 'TimeoutSec')
$script:MaxAtLeastDefault = @(
    @('MaxTop', 'DefaultTop'),
    @('MaxLogTailLines', 'LogTailLines'),
    @('DeployedMaxDefinitions', 'DeployedDefaultDefinitions')
)
# Built by concatenation so the text never reads as a web address in mail (see CLAUDE.md).
$script:FieldId = 'System' + '.Id'
$script:MaxLineChars = 4000
$script:MaxBodyChars = 5000000
$script:Cfg = $null
$script:ConfigError = $null
$script:Base = $null
$script:Proj = $null
$script:HostName = $null

#region Config

function Get-TfsConfigProblem {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$User, [Parameter(Mandatory)][hashtable]$Merged)

    $shown = $script:ConfigFileShown
    foreach ($key in @('CollectionUrl', 'Project')) {
        if (-not $User.ContainsKey($key) -or $User[$key] -isnot [string] -or [string]::IsNullOrWhiteSpace($User[$key])) {
            return "Config: missing or empty key $key in $shown"
        }
    }
    $ordered = @('CollectionUrl', 'Project') + @($User.Keys | Where-Object { $_ -ne 'CollectionUrl' -and $_ -ne 'Project' } | Sort-Object)
    foreach ($key in $ordered) {
        foreach ($item in @($User[$key])) {
            if ($item -is [string]) {
                $m = [regex]::Match($item, '<[A-Z][A-Z0-9_]*>')
                if ($m.Success) { return "Config: placeholder $($m.Value) not replaced (key $key) in $shown" }
            }
        }
    }
    if ($User.CollectionUrl.TrimEnd('/') -notmatch '^https?://[^/<>\s]+/') {
        return "Config: key CollectionUrl must be a full address (scheme, host, path) in $shown"
    }
    foreach ($key in $script:NumericKeys) {
        $v = $Merged[$key]
        if (($v -isnot [int] -and $v -isnot [long]) -or $v -lt 1) {
            return "Config: key $key must be a positive integer in $shown"
        }
    }
    foreach ($pair in $script:MaxAtLeastDefault) {
        if ($Merged[$pair[0]] -lt $Merged[$pair[1]]) {
            return "Config: $($pair[0]) must be at least $($pair[1]) in $shown"
        }
    }
    if (@($Merged.ClosedStates).Count -lt 1) {
        return "Config: key ClosedStates needs at least one state in $shown"
    }
    foreach ($state in @($Merged.ClosedStates)) {
        if ($state -isnot [string] -or [string]::IsNullOrWhiteSpace($state)) {
            return "Config: key ClosedStates must be a list of non-empty strings in $shown"
        }
    }
    foreach ($key in $script:PathKeys) {
        if ($Merged[$key] -isnot [string]) { return "Config: key $key must be a string (a folder path) in $shown" }
    }
    if ([string]::IsNullOrWhiteSpace($Merged.WikiIndexRoot)) { return "Config: key WikiIndexRoot must not be empty in $shown" }
    return $null
}

function Get-TfsConfigPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    # Sets $script:ConfigFileShown to a name that never contains the user's folder. Returns the file to read, or $null when none exists.
    if ($env:CLAUDE_TFS_CONFIG) {
        $script:ConfigFileShown = 'the file named in CLAUDE_TFS_CONFIG'
        if (Test-Path -LiteralPath $env:CLAUDE_TFS_CONFIG) { return $env:CLAUDE_TFS_CONFIG }
        return $null
    }
    $script:ConfigFileShown = '~\.claude\tfs-config.psd1'
    # Not $home: PowerShell variable names ignore case, and $HOME is read-only.
    $profileDir = $env:USERPROFILE
    if (-not $profileDir) { $profileDir = $HOME }
    if ($profileDir) {
        $shared = Join-Path (Join-Path $profileDir '.claude') $script:ConfigFileName
        if (Test-Path -LiteralPath $shared) { return $shared }
    }
    return $null
}

function Import-TfsConfig {
    [CmdletBinding()]
    [OutputType([void])]
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Base and Proj are published on purpose so the raw REST snippets in the skill references keep working; module functions only use the script-scope copies.')]
    param()

    $script:Cfg = $null
    $script:Base = $null
    $script:Proj = $null
    $script:HostName = $null
    $script:ConfigError = $null
    $path = Get-TfsConfigPath
    $script:ConfigPath = $path
    $problem = $null
    $user = $null
    if (-not $path) {
        $problem = "Config: file not found: $($script:ConfigFileShown) (copy tfs-config.template.psd1 from ~\.claude there and fill it in)"
    }
    else {
        try { $user = Import-PowerShellDataFile -LiteralPath $path }
        catch { $problem = "Config: cannot read $($script:ConfigFileShown) (syntax error)" }
    }
    $merged = @{}
    if (-not $problem) {
        foreach ($key in $script:Defaults.Keys) { $merged[$key] = $script:Defaults[$key] }
        foreach ($key in $user.Keys) { $merged[$key] = $user[$key] }
        if ($user.ContainsKey('ClosedStates')) { $merged.ClosedStates = @($user.ClosedStates) }
        $problem = Get-TfsConfigProblem -User $user -Merged $merged
    }
    if ($problem) {
        $script:ConfigError = $problem
        Remove-Variable -Name Base, Proj -Scope Global -ErrorAction SilentlyContinue
        Write-Warning $problem
        return
    }
    $script:Cfg = $merged
    $script:Base = $user.CollectionUrl.TrimEnd('/')
    $script:Proj = $user.Project
    $script:HostName = ([uri]$script:Base).Host
    $global:Base = $script:Base
    $global:Proj = $script:Proj
    if ($script:Base -like 'http://*') {
        Write-Warning 'Config: CollectionUrl uses http, so integrated authentication travels in cleartext'
    }
}

function Assert-TfsConfig {
    [CmdletBinding()]
    [OutputType([void])]
    param()
    if ($script:ConfigError) { throw $script:ConfigError }
}

function Get-TfsSetting {
    <#
.SYNOPSIS
Returns one value from the shared TFS config (~\.claude\tfs-config.psd1), for the other TFS skills.
.DESCRIPTION
The file value when the config loaded, otherwise the built-in default (so local-only settings such as WikiIndexRoot still work while the server part of the config is broken). Throws for an unknown name.
.PARAMETER Name
A config key, for example WikiIndexRoot, CodeCacheRoot, TimeoutSec, DefaultTop.
.EXAMPLE
Get-TfsSetting -Name WikiIndexRoot
#>
    [CmdletBinding()]
    [OutputType([object])]
    param([Parameter(Mandatory)][string]$Name)

    if ($script:Cfg -and $script:Cfg.ContainsKey($Name)) { return $script:Cfg[$Name] }
    if ($Name -eq 'CollectionUrl' -or $Name -eq 'Project') {
        if ($script:ConfigError) { throw $script:ConfigError }
    }
    if ($script:Defaults.ContainsKey($Name)) { return $script:Defaults[$Name] }
    throw "Config: unknown setting $Name"
}

#endregion Config

#region Helpers

function ConvertTo-TfsPsObject {
    [CmdletBinding()]
    [OutputType([object], [object[]], [pscustomobject])]
    param($InputValue)

    if ($null -eq $InputValue) { return $null }
    if ($InputValue -is [System.Collections.IDictionary]) {
        $h = [ordered]@{}
        foreach ($k in @($InputValue.Keys)) {
            $n = [string]$k
            $i = 2
            while ($h.Contains($n)) { $n = "${k}_$i"; $i++ }
            $h[$n] = ConvertTo-TfsPsObject -InputValue $InputValue[$k]
        }
        return [pscustomobject]$h
    }
    if ($InputValue -is [System.Collections.IEnumerable] -and $InputValue -isnot [string]) {
        $list = New-Object System.Collections.Generic.List[object]
        foreach ($x in $InputValue) { $list.Add((ConvertTo-TfsPsObject -InputValue $x)) }
        return , ($list.ToArray())
    }
    return $InputValue
}

function ConvertFrom-TfsJson {
    [CmdletBinding()]
    [OutputType([object], [string])]
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCompatibleCommands', '', Justification = 'The -AsHashtable branch only runs on PowerShell 6 and later (guarded by PSVersion.Major).')]
    param([Parameter(Mandatory)][string]$Text)

    # Windows PowerShell 5.1 ConvertFrom-Json fails on very large documents and on keys that differ only in case, so fall back step by step.
    try { return ($Text | ConvertFrom-Json) }
    catch { Write-Verbose 'ConvertFrom-Json failed, trying fallback parsers' }
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        try { return ConvertTo-TfsPsObject -InputValue ($Text | ConvertFrom-Json -AsHashtable) }
        catch { Write-Verbose 'ConvertFrom-Json -AsHashtable failed' }
    }
    try {
        Add-Type -AssemblyName System.Web.Extensions
        $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $js.MaxJsonLength = [int]::MaxValue
        return ConvertTo-TfsPsObject -InputValue ($js.DeserializeObject($Text))
    }
    catch { Write-Verbose 'JavaScriptSerializer failed' }
    throw 'JSON could not be parsed'
}

function Hide-TfsSecret {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    # Cap first: bounds the regex work on hostile or huge lines (ReDoS) and the size of anything printed.
    $t = $Text
    if ($t.Length -gt $script:MaxLineChars) { $t = $t.Substring(0, $script:MaxLineChars) + '...[truncated]' }
    if ($script:Base) { $t = [regex]::Replace($t, [regex]::Escape($script:Base), '<base>', 'IgnoreCase') }
    if ($script:HostName) { $t = [regex]::Replace($t, [regex]::Escape($script:HostName), '<host>', 'IgnoreCase') }
    $t = [regex]::Replace($t, '://[^/\s:@]+:[^@\s]+@', '://***@')
    $t = [regex]::Replace($t, 'eyJ[\w-]+\.[\w-]+\.[\w-]+', '***')
    $t = [regex]::Replace($t, '(?i)bearer\s+\S+', 'Bearer ***')
    $t = [regex]::Replace($t, '(?i)\bbasic\s+[A-Za-z0-9+/=]{8,}', 'Basic ***')
    $t = [regex]::Replace($t, '(?i)(password|passwd|pwd|secret|token|api[_-]?key|accesskey|connectionstring|authorization)\s*[:=]\s*("[^"]*"|\S+)', '$1=***')
    $t = [regex]::Replace($t, '\b[a-z0-9]{52}\b', '***')
    return $t
}

function Get-TfsTop {
    [CmdletBinding()]
    [OutputType([int])]
    param([int]$Top = 0)

    if ($Top -le 0) { return [int]$script:Cfg.DefaultTop }
    if ($Top -gt $script:Cfg.MaxTop) {
        Write-Warning "Top capped at $($script:Cfg.MaxTop)"
        return [int]$script:Cfg.MaxTop
    }
    return $Top
}

function Get-TfsErrorInfo {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord)

    # One mapping for every place that reports a failure: HTTP n, NETWORK, PARSE, REDIRECT, TOOBIG, or ERROR (not raised by Invoke-Tfs).
    $data = $ErrorRecord.Exception.'Data'
    $kind = 'ERROR'
    $code = 0
    if ($data.Contains('Kind')) {
        $kind = [string]$data['Kind']
        if ($data.Contains('StatusCode')) { $code = [int]$data['StatusCode'] }
    }
    $label = $kind
    if ($kind -eq 'HTTP') { $label = "HTTP $code" }
    return [pscustomobject][ordered]@{ Kind = $kind; Code = $code; Label = $label }
}

function Format-TfsRef {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][string]$Ref)

    if ([string]::IsNullOrEmpty($Ref)) { return '' }
    return ($Ref -replace '^refs/heads/', '')
}

function Format-TfsDate {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()]$Value)

    # Windows PowerShell 5.1 leaves ISO dates as strings, PowerShell 7 converts them to [datetime]; both end up as UTC text.
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $format = 'yyyy-MM-dd HH:mm'
    if ($null -eq $Value) { return '' }
    if ($Value -is [datetime]) {
        $utc = $Value
        if ($Value.Kind -eq [System.DateTimeKind]::Unspecified) { $utc = [datetime]::SpecifyKind($Value, [System.DateTimeKind]::Utc) }
        return $utc.ToUniversalTime().ToString($format, $invariant)
    }
    $s = [string]$Value
    if ([string]::IsNullOrWhiteSpace($s)) { return '' }
    $parsed = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse($s, $invariant, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) {
        return $parsed.UtcDateTime.ToString($format, $invariant)
    }
    return $s
}

function ConvertTo-TfsUtcIso {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][datetime]$Value)

    return $Value.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-TfsException {
    [CmdletBinding()]
    [OutputType([System.Exception])]
    param(
        [Parameter(Mandatory)][string]$Message,
        [Parameter(Mandatory)][int]$Code,
        [Parameter(Mandatory)][string]$Kind
    )

    $ex = New-Object System.Exception((Hide-TfsSecret -Text $Message))
    $ex.'Data'['StatusCode'] = $Code
    $ex.'Data'['Kind'] = $Kind
    return $ex
}

function Get-TfsHttpException {
    [CmdletBinding()]
    [OutputType([System.Exception])]
    param(
        [Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord,
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Path
    )

    # A new exception is built on purpose: the original message and ResponseUri contain the server name.
    $code = 0
    $response = $ErrorRecord.Exception.Response
    if ($null -ne $response -and $response.PSObject.'Properties'['StatusCode']) {
        try { $code = [int]$response.StatusCode } catch { $code = 0 }
    }
    $kind = 'HTTP'
    $detail = ''
    if ($code -ge 300 -and $code -lt 400) {
        $kind = 'REDIRECT'
        $detail = 'REDIRECT not followed'
    }
    elseif ($code -eq 0 -and $ErrorRecord.Exception.Message -match '(?i)redirect') {
        # Windows PowerShell 5.1 can raise the exceeded-redirection error without a response object.
        $kind = 'REDIRECT'
        $detail = 'REDIRECT not followed'
    }
    elseif ($code -eq 0) {
        $kind = 'NETWORK'
        $inner = $ErrorRecord.Exception
        if ($inner -is [System.Net.WebException]) { $detail = 'NETWORK ' + $inner.Status.ToString() }
        else { $detail = 'NETWORK ' + $inner.GetType().Name }
    }
    elseif ($null -ne $ErrorRecord.ErrorDetails) {
        try { $detail = [string](($ErrorRecord.ErrorDetails.Message | ConvertFrom-Json).message) } catch { $detail = '' }
    }
    return Get-TfsException -Message "HTTP $code $Method $Path :: $detail" -Code $code -Kind $kind
}

function Assert-TfsSafeSegment {
    [CmdletBinding()]
    [OutputType([void])]
    param([AllowNull()][string]$Value, [Parameter(Mandatory)][string]$Name)

    # '.' and '..' are not escaped by EscapeDataString and would walk out of the intended URL path.
    foreach ($segment in ($Value -split '[/\\]')) {
        if ($segment -eq '.' -or $segment -eq '..') { throw "$Name must not contain '.' or '..' path segments" }
    }
}

function Get-TfsResponseText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Response)

    # Windows PowerShell 5.1 decodes a response without charset as ISO-8859-1 (breaks Hebrew), so decode the raw bytes as UTF-8.
    $text = $null
    $stream = $null
    if ($Response.PSObject.'Properties'['RawContentStream']) { $stream = $Response.RawContentStream }
    if ($stream -is [System.IO.MemoryStream]) {
        $text = [System.Text.Encoding]::UTF8.GetString($stream.ToArray())
    }
    else {
        $text = $Response.Content
        if ($text -is [byte[]]) { $text = [System.Text.Encoding]::UTF8.GetString($text) }
    }
    if ($null -eq $text) { return '' }
    return ([string]$text).TrimStart([char]0xFEFF)
}

#endregion Helpers

#region Invoke-Tfs

<#
.SYNOPSIS
Calls any TFS _apis path with Windows integrated auth and returns the parsed JSON (or text, or $null).
.DESCRIPTION
Always appends api-version (default 6.0). Paths are relative to the collection URL, so project-level paths start with $Proj. HTTP errors throw a new exception whose message is 'HTTP <code> <method> <path> :: <server message>' (code 0 = network) and whose Data['StatusCode'] holds the code and Data['Kind'] one of HTTP, NETWORK, PARSE, REDIRECT, TOOBIG; the server name is never included, but the path (with the project name) is. A 3xx is never followed (REDIRECT). A body that is not JSON (an HTML login page) throws PARSE unless -Raw is used; bodies over 5,000,000 characters throw TOOBIG.
.PARAMETER Path
Relative path including any query string. Write a literal $top as a backtick-escaped `$top and use ${id}? before a query.
.PARAMETER Body
Object (sent as compact JSON, UTF-8) or a string (sent unchanged).
.PARAMETER Raw
Return the response text without JSON parsing (logs, $format=text). Required for any non-JSON answer.
.PARAMETER OutFile
Save the response body to this file unchanged (binary downloads such as attachments) and return the file (FileInfo). Nothing is parsed or capped.
.PARAMETER TimeoutSec
Overrides the configured TimeoutSec for this call (for example a large zip download). 0 = the configured value.
.EXAMPLE
Invoke-Tfs '_apis/projects?`$top=2'
#>
function Invoke-Tfs {
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Path,
        [ValidateSet('GET', 'POST', 'PATCH', 'PUT', 'DELETE')][string]$Method = 'GET',
        [object]$Body = $null,
        [string]$Ver = '6.0',
        [string]$ContentType = 'application/json',
        [switch]$Raw,
        [string]$OutFile,
        [int]$TimeoutSec = 0
    )

    Assert-TfsConfig
    $rel = $Path.TrimStart('/')
    $sep = '?'
    if ($rel.Contains('?')) { $sep = '&' }
    $req = @{
        Uri                   = $script:Base + '/' + $rel + $sep + 'api-version=' + $Ver
        Method                = $Method
        UseDefaultCredentials = $true
        UseBasicParsing       = $true
        TimeoutSec            = $script:Cfg.TimeoutSec
        MaximumRedirection    = 0
        ErrorAction           = 'Stop'
    }
    if ($null -ne $Body) {
        $json = $Body
        if ($Body -isnot [string]) { $json = ConvertTo-Json -InputObject $Body -Depth 20 -Compress }
        $req.Body = [System.Text.Encoding]::UTF8.GetBytes($json)
        $req.ContentType = "$ContentType; charset=utf-8"
    }
    if ($TimeoutSec -gt 0) { $req.TimeoutSec = $TimeoutSec }
    if ($OutFile) {
        # Binary download (for example a wiki attachment): the body goes straight to the file and is never parsed.
        $req.OutFile = $OutFile
        $req.PassThru = $true
    }
    Write-Verbose "$Method $rel"
    $savedProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try { $resp = Invoke-WebRequest @req }
    catch { throw (Get-TfsHttpException -ErrorRecord $_ -Method $Method -Path $rel) }
    finally { $ProgressPreference = $savedProgress }

    $status = 200
    if ($resp.PSObject.'Properties'['StatusCode']) { $status = [int]$resp.StatusCode }
    if ($status -ge 300 -and $status -lt 400) {
        throw (Get-TfsException -Message "HTTP $status $Method $rel :: REDIRECT not followed" -Code $status -Kind 'REDIRECT')
    }
    if ($OutFile) {
        if (-not (Test-Path -LiteralPath $OutFile)) { throw (Get-TfsException -Message "HTTP $status $Method $rel :: no file was written" -Code $status -Kind 'PARSE') }
        return (Get-Item -LiteralPath $OutFile)
    }
    $text = Get-TfsResponseText -Response $resp
    if ($text.Length -gt $script:MaxBodyChars) {
        throw (Get-TfsException -Message "HTTP $status $Method $rel :: TOOBIG (body over $($script:MaxBodyChars) characters)" -Code $status -Kind 'TOOBIG')
    }
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    if ($Raw) { return $text }
    $trimmed = $text.TrimStart()
    $parseError = Get-TfsException -Message "HTTP $status $Method $rel :: PARSE" -Code $status -Kind 'PARSE'
    if (-not ($trimmed.StartsWith('{') -or $trimmed.StartsWith('['))) { throw $parseError }
    try { return (ConvertFrom-TfsJson -Text $text) }
    catch { throw $parseError }
}

#endregion Invoke-Tfs

#region Setup check

function Get-TfsAreaResult {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Area,
        [Parameter(Mandatory)][scriptblock]$Probe
    )

    $result = 'PASS'
    $code = ''
    try {
        if (-not (& $Probe)) {
            $result = 'FAIL'
            $code = 'PARSE'
        }
    }
    catch {
        $result = 'FAIL'
        $info = Get-TfsErrorInfo -ErrorRecord $_
        if ($info.Kind -eq 'HTTP') { $code = $info.Code } else { $code = $info.Kind }
    }
    return [pscustomobject][ordered]@{ Area = $Area; Result = $result; Code = $code }
}

<#
.SYNOPSIS
First-run check of config, connectivity, authentication and read access. Prints Area, Result (PASS/FAIL/SKIP) and Code only.
.DESCRIPTION
Read-only apart from one small WIQL query. Never prints server, project, user or server messages, so the three-column table is safe to read aloud or retype. Code is empty, an HTTP status, CONFIG, NETWORK, PARSE, REDIRECT, TOOBIG or ERROR. After a Config failure or a network failure the remaining areas are SKIP.
.EXAMPLE
Test-TfsSetup
#>
function Test-TfsSetup {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $areas = @('Connectivity', 'Auth', 'Project', 'WIQL', 'Repos', 'Builds', 'Deployments')
    if ($script:ConfigError) {
        [pscustomobject][ordered]@{ Area = 'Config'; Result = 'FAIL'; Code = 'CONFIG' }
        foreach ($a in $areas) { [pscustomobject][ordered]@{ Area = $a; Result = 'SKIP'; Code = '' } }
        return
    }
    [pscustomobject][ordered]@{ Area = 'Config'; Result = 'PASS'; Code = '' }
    $proj = $script:Proj
    $probes = [ordered]@{
        Connectivity = { $r = Invoke-Tfs -Path '_apis/projects?$top=1'; $null -ne $r -and $r -isnot [string] }
        Auth         = { $r = Invoke-Tfs -Path '_apis/connectionData' -Ver '6.0-preview.1'; $null -ne $r -and $r -isnot [string] -and $null -ne $r.authenticatedUser.'id' }
        Project      = { $r = Invoke-Tfs -Path ('_apis/projects/' + [uri]::EscapeDataString($proj)); $null -ne $r -and $r -isnot [string] }
        WIQL         = {
            $q = 'SELECT [' + $script:FieldId + '] FROM WorkItems WHERE [System.TeamProject] = @project AND [System.AssignedTo] = @Me'
            $r = Invoke-Tfs -Path ($proj + '/_apis/wit/wiql?$top=1') -Method POST -Body @{ query = $q }
            $null -ne $r -and $r -isnot [string]
        }
        Repos        = { $r = Invoke-Tfs -Path ($proj + '/_apis/git/repositories'); $null -ne $r -and $r -isnot [string] }
        Builds       = { $r = Invoke-Tfs -Path ($proj + '/_apis/build/builds?$top=1'); $null -ne $r -and $r -isnot [string] }
        Deployments  = { $r = Invoke-Tfs -Path ($proj + '/_apis/release/deployments?$top=1'); $null -ne $r -and $r -isnot [string] }
    }
    $skipRest = $false
    foreach ($name in $areas) {
        if ($skipRest) {
            [pscustomobject][ordered]@{ Area = $name; Result = 'SKIP'; Code = '' }
            continue
        }
        $row = Get-TfsAreaResult -Area $name -Probe $probes[$name]
        if ($name -eq 'Connectivity' -and $row.Code -eq 'NETWORK') { $skipRest = $true }
        $row
    }
}

#endregion Setup check
if ($PSVersionTable.PSVersion.Major -le 5) {
    # Windows PowerShell 5.1 may default to old TLS versions; only ever add TLS 1.2.
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
}
try {
    # Hebrew output reads correctly only with a UTF-8 console encoding (no BOM); do not use chcp for this.
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
}
catch { Write-Verbose 'Console output encoding could not be set' }
Import-TfsConfig


function Get-TfsContext {
    <#
.SYNOPSIS
Returns the loaded server settings (Base, Proj, FieldId) for the topic modules, which cannot read this module's script variables.
#>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    return [pscustomobject]@{ Base = $script:Base; Proj = $script:Proj; FieldId = $script:FieldId }
}

Export-ModuleMember -Function Invoke-Tfs, Get-TfsSetting, Get-TfsContext, Test-TfsSetup, Get-TfsAreaResult, Get-TfsTop, Format-TfsDate, ConvertTo-TfsUtcIso, ConvertTo-TfsPsObject, ConvertFrom-TfsJson, Hide-TfsSecret, Get-TfsErrorInfo, Format-TfsRef, Get-TfsException, Get-TfsHttpException, Assert-TfsSafeSegment, Get-TfsResponseText, Assert-TfsConfig
