param(
    [string]$To = "",
    [Parameter(Mandatory = $true)][string]$Subject,
    [Parameter(Mandatory = $true)][string]$Body,
    [string[]]$Attachments = @()
)

# Behaviour:
#  - mail to the user himself (no -To, or every recipient resolves to his own mailbox): SENT at once,
#    subject gets the prefix "[Claude]" and the mail gets the Outlook category "Claude"
#    (an Outlook rule on that prefix/category can file it into a folder)
#  - mail to anyone else: only a DRAFT is saved in Drafts (not sent). Names (people or groups) are
#    resolved like Ctrl+K in Outlook, so a name or a partial name is enough in -To (separate with ;)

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

    foreach ($part in ($To -split ';')) {
        $p = $part.Trim()
        if ($p) { [void]$mail.Recipients.Add($p) }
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
        $mail.Send()
        Write-Output "OK: mail sent to yourself ($mySmtp), tagged [Claude]"
    }
    else {
        $mail.Subject = $Subject
        $mail.Save()
        Write-Output "OK: DRAFT saved in Drafts, NOT sent. To: $names"
    }
}
catch {
    Write-Error "FAILED: $($_.Exception.Message)"
    exit 1
}
