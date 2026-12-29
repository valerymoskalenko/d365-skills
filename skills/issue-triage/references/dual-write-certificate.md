# Dual-write on a cloud-hosted F&O VM: an expired certificate

Read this when a dual-write map can't be saved, started or stopped, the error names a sign-in, a token or `AADSTS`, and F&O runs on a **cloud-hosted (one-box) VM** in the customer's or the partner's own Azure subscription. It doesn't apply to sandbox and production environments that Microsoft runs: nobody can sign in to those servers.

This plugin can't read a VM. **The user runs the commands below on the VM** and pastes the output. You never sign in to the VM, and you never ask for a password.

## What Microsoft documents

- On a one-box VM, F&O signs in to other services as an app registration, with a certificate that is installed on the VM. `web.config` in `K:\AosService\webroot` names the app in `Aad.Realm` and the certificate in `Infrastructure.S2SCertThumbprint` and `GraphApi.GraphAPIServicePrincipalCert`. Since 15 November 2023, a new VM has no such certificate until someone creates the app registration and the certificate: [Secure one-box development environments](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/dev-tools/secure-developer-vm#external-integrations). A certificate that people create has an end date, and nothing renews it.
- That page lists what needs the certificate: importing users and Microsoft Entra groups, importing Electronic reporting configurations, and more. **It doesn't name dual-write.**
- Dual-write errors of a cloud-hosted VM are in the VM's event log **Applications and Services Logs > Microsoft > Dynamics > AX-DualWriteSync > Operational**: [General troubleshooting](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/data-entities/dual-write/dual-write-troubleshooting#check-synchronization-errors-on-the-virtual-machine-for-the-finance-and-operations-app). Its full name is `Microsoft-Dynamics-AX-DualWriteSync/Operational`.
- `AADSTS` codes are in [Microsoft Entra authentication and authorization error codes](https://learn.microsoft.com/entra/identity-platform/reference-error-codes). The list has no code that names an expired certificate. `AADSTS700027` is "Client assertion failed signature validation", which a certificate that isn't registered on the app causes too.

## What isn't documented

That dual-write on such a VM signs in to Dataverse with this certificate is a conclusion from practice, not a statement by Microsoft. So an expired certificate alone is **Possible**. It's **Confirmed** only with both facts from this VM: the certificate in `web.config` has ended or is missing, and an error in the dual-write log from the time of the problem says that this certificate was refused or not found.

## Commands for the user

Ask the user to open **Windows PowerShell as administrator** on the VM (it has version 5.1) and to run both blocks. They only read. They show a thumbprint, dates, event numbers, and an error code or one of three fixed words: no key, no password, and no text of an event.

**1. The certificate that `web.config` names.** Only one key of the file is read:

```powershell
$configPath = 'K:\AosService\WebRoot\web.config', 'C:\AosService\WebRoot\web.config' | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $configPath) { 'No web.config of F&O in K:\AosService\WebRoot or C:\AosService\WebRoot. Nothing was read.' } else {
    $found = Select-String -Path $configPath -Pattern 'key="Infrastructure\.S2SCertThumbprint" value="([0-9A-Fa-f]{40})"' | Select-Object -First 1
    if (-not $found) { 'web.config has no thumbprint in Infrastructure.S2SCertThumbprint.' } else {
        $thumbprint = $found.Matches[0].Groups[1].Value
        $certificate = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Thumbprint -eq $thumbprint }
        if (-not $certificate) { "No certificate with the thumbprint $thumbprint in LocalMachine\My." } else { $certificate | Select-Object Thumbprint, NotBefore, NotAfter, HasPrivateKey | Format-List }
        "Now: $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
    }
}
```

**2. Token errors in the dual-write log, for the last 7 days.** The second line shows an error if the VM has no such log. Each event is searched for an `AADSTS` code, or else for the words "access token", "Failed to authenticate" or "certificate", and only what was found is shown:

```powershell
$logName = 'Microsoft-Dynamics-AX-DualWriteSync/Operational'
Get-WinEvent -ListLog $logName | Select-Object LogName, IsEnabled, RecordCount | Format-List
$events = @(); $isRead = $true
try { $events = @(Get-WinEvent -FilterHashtable @{ LogName = $logName; StartTime = (Get-Date).AddDays(-7) } -ErrorAction Stop) } catch {
    $reason = ($_.FullyQualifiedErrorId -split ',')[0]
    if ($reason -ne 'NoMatchingEventsFound') { $isRead = $false; "Not read: $reason" }
}
if ($isRead) { "Events in the last 7 days: $($events.Count)" }
$events | ForEach-Object {
    $text = [string]$_.Message + ' ' + $_.ToXml()
    $sign = [regex]::Match($text, 'AADSTS[0-9]+').Value
    if (-not $sign) { $sign = [regex]::Match($text, 'access token|Failed to authenticate|certificate', 'IgnoreCase').Value }
    [pscustomobject]@{ Time = $_.TimeCreated; Id = $_.Id; Level = $_.LevelDisplayName; Sign = $sign }
} | Where-Object { $_.Sign } | Group-Object Sign, Id, Level | ForEach-Object {
    '{0} events with {1}, newest {2:yyyy-MM-dd HH:mm} (time of the VM)' -f $_.Count, $_.Name, ($_.Group | Sort-Object Time | Select-Object -Last 1).Time
}
```

## How to read the output

| Output | Meaning |
| --- | --- |
| `NotAfter` is before `Now`, and block 2 shows errors with `AADSTS700027` since that date | Confirmed: F&O can't get a token, because its certificate has ended |
| `NotAfter` is before `Now`, and block 2 shows only another code or one of the words | Likely. Another code can have another cause, and an event with only a word may not be an error. Look up the code in Microsoft's list, and ask the user to open one of these events in Event Viewer and tell you what it says about the certificate |
| "No certificate with the thumbprint" | The certificate isn't on the VM, for example after someone removed it. With errors in the log that fit, Likely, until the user opens one that names the certificate |
| `NotAfter` is in the future, and `HasPrivateKey` is `True` | The certificate on the VM is valid. The app registration can still have another or an ended certificate: an administrator compares the thumbprint under **Certificates & secrets** of the app in `Aad.Realm`. Otherwise, look for another cause |
| No events with a code or a word | These 7 days of the log show no token error. That isn't proof that there was none: the error can be older, or have another text. The user can open the errors from the time of the problem in Event Viewer, in the place that Microsoft's page names, and tell you what they say |
| "No web.config of F&O", "web.config has no thumbprint", `IsEnabled : False`, "Not read", or an error for the log in block 2 | Not read. This may not be a one-box VM, or F&O is in another folder. Say that this check didn't run |

Times are in the time zone of the VM. Compare them with the time of the problem.

The same certificate serves the features that Microsoft's page lists. If importing users or Electronic reporting configurations fails on this VM too, that fits. If they work, the certificate is probably fine.

## The fix is the owner's step

A new certificate changes the app registration in the customer's tenant and files on the VM, and it restarts F&O. Never do it, and never write a script for it as part of the analysis. Give the owner Microsoft's steps: [Set up a new application and certificate registration](https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/dev-tools/secure-developer-vm#set-up-a-new-application-and-certificate-registration). Someone with rights on the app registration does the part in Microsoft Entra ID. Suggest a reminder before the new end date.
