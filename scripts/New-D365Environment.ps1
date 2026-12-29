#Requires -Version 7.4
<#
.SYNOPSIS
    Creates one new F&O sandbox, a developer environment (UDE) or a normal sandbox (USE), from a draft file, and shows how
    far it is.
.DESCRIPTION
    Preview (-DraftFile): reads only. It checks the rules (name, address, location, template, license, storage), chooses the
    way, and shows everything that will be created and in which tenant. It creates nothing. The checks follow as rows.
    Execute (-Draft <hash> -Execute '<word>'): only after the user's yes to the preview. Everything is read again, and it
    stops if anything isn't as in the preview. Then it starts the creation once.
    Progress (-Run <hash>): reads how far it is. It takes about 2 to 3 hours, and this script never waits for it.

    The normal way is d365bap.tools, in its own process with the sign-in of the project: the tenant and the account of its
    own token are checked before it creates anything. In a tenant that must choose a macro region, and with
    "method":"Microsoft", it is one documented request of Microsoft instead.
    It never creates a production environment, never copies, changes or deletes one.

    Status:
    - preview: nothing was created.
    - duplicate, refused: the name is used, or a rule isn't met. Nothing was created, and there is no draft.
    - not-installed: d365bap.tools is missing or has another version. Nothing was created.
    - done: the creation has started. F&O isn't ready yet.
    - rejected: refused, or stopped before anything was sent. Nothing was created.
    - unknown: no clear answer. It may have started. Read the progress, and never start it again before that.
    - Any other status is an error, and nothing was created.
.PARAMETER DraftFile
    A JSON file with one of these:
    {"operation":"environmentCreate","name":"Contoso-DEV2","domain":"contoso-dev2","kind":"UDE","location":"unitedstates",
     "demoData":false}
    {"operation":"environmentCreate","name":"Contoso-UAT2","domain":"contoso-uat2","kind":"USE","location":"unitedstates",
     "template":"D365_FinOps_Finance","demoData":false}
    {"operation":"environmentContinue","run":"<64 characters>"}
    Optional: "language" (1033), "currency" ("USD"), "version" ("10.0.49", only d365bap.tools), "securityGroupId", "method",
    and "macroRegion" instead of "location".
.EXAMPLE
    .\New-D365Environment.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -DraftFile 'C:\Temp\draft.json'
.EXAMPLE
    .\New-D365Environment.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -Draft '<64 characters>' -Execute 'EnvironmentCreate'
.EXAMPLE
    .\New-D365Environment.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -Run '<64 characters>'
#>
[CmdletBinding(DefaultParameterSetName = 'Preview')]
param(
    [Parameter(Mandatory)][string]$ProjectFolder,
    [Parameter(Mandatory, ParameterSetName = 'Preview')][string]$DraftFile,
    [Parameter(Mandatory, ParameterSetName = 'Execute')][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Draft,
    [Parameter(Mandatory, ParameterSetName = 'Execute')][ValidateSet('EnvironmentCreate', 'EnvironmentContinue', IgnoreCase = $false)][string]$Execute,
    [Parameter(Mandatory, ParameterSetName = 'Progress')][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Run
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'PowerPlatform', 'EnvironmentInfo', 'TenantLicense', 'EnvironmentCheck', 'ChangeDraft', 'BapTools', 'EnvironmentCreate') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

# One full path for the whole run: PowerShell and .NET can have different current folders.
$ProjectFolder = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($ProjectFolder)
$config = Get-D365ProjectConfig -Path $ProjectFolder
$folder = Get-EnvironmentDraftFolder
if ($PSCmdlet.ParameterSetName -eq 'Progress') {
    $row = Get-EnvironmentProgress -Config $config -Run $Run -Folder $folder
    $row
    Save-D365Usage -Result $row
    return
}
$checks = @()
try {
    if ($PSCmdlet.ParameterSetName -eq 'Execute') {
        $row = Complete-EnvironmentCreate -Config $config -ProjectFolder $ProjectFolder -Hash $Draft -Folder $folder -Execute $Execute
    } else {
        $preview = New-EnvironmentDraft -Config $config -Request (Read-EnvironmentInput -Path $DraftFile) -ProjectFolder $ProjectFolder -Folder $folder
        $row = $preview.Row
        $checks = $preview.Checks
    }
} catch {
    # Both functions throw only before anything is sent.
    $errorRecord = $_
    $message = ConvertTo-OneLine -Text $errorRecord.Exception.Message
    if ($message -notmatch 'Nothing was (sent|created)') { $message += ' Nothing was created.' }
    [pscustomobject]@{ Project = $config.Name; Status = Get-D365ErrorStatus -ErrorRecord $errorRecord; Note = $message }
    Save-D365Usage -ErrorRecord $errorRecord
    return
}
$row
$checks
Save-D365Usage -Result $row
