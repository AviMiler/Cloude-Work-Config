param(
    [string]$To = "",
    [Parameter(Mandatory = $true)][string]$Subject,
    [Parameter(Mandatory = $true)][string]$Body,
    [string[]]$Attachments = @(),
    [switch]$Send
)

# Behaviour (sending is blocked by default):
#  - no -Send: ONLY a DRAFT is saved in Drafts, for every recipient. Nothing is sent
#  - -Send: allowed ONLY when every recipient is the user himself; it then sends at once with the
#    subject prefix "[Claude]" and the Outlook category "Claude" (an Outlook rule can file it into a folder).
#    Use -Send only after the user explicitly approved sending that mail
#  - any recipient other than the user: NEVER sent, even with -Send. Only a draft; the user sends it himself
#  - after saving a draft it prints a line "DRAFT LINK: outlook:<id>" (opens the draft in classic Outlook)
#  - self aliases in -To (me, my mail, myself, אני, לי, לעצמי, ...) = the user's own mailbox, also mixed with other
#    names (me;Name). A mail with any other recipient is a draft only
#  - names (people or groups) are resolved like Ctrl+K in Outlook, so a name or a partial name is
#    enough in -To (separate several with ;)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if (-not $Subject -or -not $Body) {
    Write-Error "Subject and Body are required"
    exit 1
}

function Get-SmtpOf($entry) {
    if (-not $entry) { return "" }
    $u = $entry.GetExchangeUser()
    if ($u) { return [string]$u.'PrimarySmtpAddress' }
    return [string]$entry.'Address'
}

try {
    $outlook = New-Object -ComObject Outlook.Application
    $mail = $outlook.CreateItem(0)
    $mySmtp = Get-SmtpOf $outlook.Session.CurrentUser.AddressEntry

    # No recipient (or an unfilled <PLACEHOLDER>): the signed-in user's own mailbox
    if (-not $To -or $To -match '[<>]') { $To = $mySmtp }

    # Self aliases inside -To (alone or among others) mean the user's own mailbox
    $selfWords = @('me', 'my', 'my mail', 'self', 'myself', 'i', 'אני', 'לי', 'אליי', 'עצמי', 'לעצמי', 'שבס', 'למייל')
    $seen = @{}
    foreach ($part in ($To -split ';')) {
        $p = $part.Trim()
        if ($p -and ($selfWords -contains $p.ToLower())) { $p = $mySmtp }
        if ($p -and -not $seen.ContainsKey($p.ToLower())) {
            $seen[$p.ToLower()] = $true
            [void]$mail.Recipients.Add($p)
        }
    }
    if ($mail.Recipients.Count -eq 0) {
        Write-Error "FAILED: no recipient"
        exit 1
    }
    if (-not $mail.Recipients.ResolveAll()) {
        $bad = @($mail.Recipients | Where-Object { -not $_.Resolved } | ForEach-Object { $_.'Name' }) -join ', '
        Write-Error "FAILED: Outlook could not resolve (or the name is ambiguous): $bad. Try a fuller name or a full address with -To"
        exit 1
    }

    $allSelf = $true
    foreach ($r in $mail.Recipients) {
        if ((Get-SmtpOf $r.AddressEntry) -ne $mySmtp) { $allSelf = $false }
    }
    $names = @($mail.Recipients | ForEach-Object { $_.'Name' }) -join '; '

    $mail.Body = $Body
    foreach ($file in $Attachments) {
        if (Test-Path $file) { [void]$mail.Attachments.Add((Resolve-Path $file).Path) }
        else { Write-Error "Attachment not found: $file"; exit 1 }
    }

    if ($allSelf) {
        $mail.Subject = "[Claude] " + $Subject
        $mail.Categories = "Claude"
    }
    else {
        $mail.Subject = $Subject
    }

    if ($Send -and $allSelf) {
        $mail.Send()
        Write-Output "OK: mail SENT to yourself ($mySmtp), tagged [Claude]"
    }
    else {
        $mail.Save()
        $link = "outlook:" + $mail.'EntryID'
        if ($Send) { Write-Output "OK: DRAFT saved in Drafts, NOT sent (sending to others is blocked). To: $names" }
        else { Write-Output "OK: DRAFT saved in Drafts, NOT sent. To: $names" }
        Write-Output "DRAFT LINK: $link"
    }
}
catch {
    Write-Error "FAILED: $($_.Exception.Message)"
    exit 1
}
