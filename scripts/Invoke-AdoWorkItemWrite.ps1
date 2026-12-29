#Requires -Version 7.4
<#
.SYNOPSIS
    Creates one Azure DevOps work item, adds one comment, or changes the state of one work item, from a draft file.
.DESCRIPTION
    Preview (-DraftFile): reads the project only. Checks the type, the parent or work item and work items with
    the same title. Saves the draft and shows everything that would be written, the account, and the draft hash.
    It sends no write request.
    Execute (-Draft <hash> -Execute 'AdoWorkItemWrite'): only after the user's yes to the preview. The script reads
    the saved draft, checks it and the project again, and sends one request without retries. For a new work item,
    Azure DevOps first checks it without saving it. Then the script reads the result back.

    Status:
    - preview: nothing was written.
    - created / commented / changed: Azure DevOps accepted it. Verified shows whether the read-back matched.
    - rejected: Azure DevOps refused it. Nothing was written.
    - unknown: no clear answer. It may have been written. Don't send it again before you check.
    - Any other status is an error, and nothing was written.
.PARAMETER DraftFile
    A JSON file. Create: {"operation":"create","type":"Task","title":"...","description":"Markdown",
    "parent":123,"tags":["..."]}. Comment: {"operation":"comment","workItem":123,"text":"Markdown"}.
    Both can have "adoProject":"organization/project" if the folder has several Azure DevOps projects.
.PARAMETER Execute
    Must be exactly AdoWorkItemWrite, in this case, so that nothing is written by mistake.
.EXAMPLE
    .\Invoke-AdoWorkItemWrite.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -DraftFile 'C:\Temp\draft.json'
.EXAMPLE
    .\Invoke-AdoWorkItemWrite.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -Draft '<64 characters>' -Execute 'AdoWorkItemWrite'
#>
[CmdletBinding(DefaultParameterSetName = 'Preview')]
param(
    [Parameter(Mandatory)][string]$ProjectFolder,
    [Parameter(Mandatory, ParameterSetName = 'Preview')][string]$DraftFile,
    [Parameter(ParameterSetName = 'Preview')][string]$AdoProject,
    [Parameter(Mandatory, ParameterSetName = 'Execute')][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Draft,
    [Parameter(Mandatory, ParameterSetName = 'Execute')][ValidateSet('AdoWorkItemWrite', IgnoreCase = $false)][string]$Execute
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoDraft') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

# One full path for the whole run. PowerShell and .NET can have different current folders, so a relative path
# could otherwise mean one folder for the configuration and another one in the saved draft.
$ProjectFolder = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($ProjectFolder)
$config = Get-D365ProjectConfig -Path $ProjectFolder
$folder = Get-AdoDraftFolder
try {
    if ($PSCmdlet.ParameterSetName -eq 'Execute') {
        $row = Complete-AdoWorkItemWrite -Config $config -ProjectFolder $ProjectFolder -Hash $Draft -Folder $folder -Execute $Execute
    } else {
        $content = Read-AdoDraftInput -Path $DraftFile
        $name = $AdoProject ? $AdoProject : $content.AdoProject
        $entries = @(Select-AdoEntry -Config $config -Name $name)
        if ($entries.Count -gt 1) {
            $names = ($entries | ForEach-Object { "$($_.Organization)/$($_.Project)" }) -join ', '
            throw "Several Azure DevOps projects match: $names. Add `"adoProject`": `"organization/project`" to the draft. Nothing was sent."
        }
        $row = New-AdoWorkItemDraft -Config $config -Entry $entries[0] -Content $content -ProjectFolder $ProjectFolder -Folder $folder
    }
} catch {
    # Both functions throw only before a write request. Nothing after it may be reported as "nothing was written".
    $errorRecord = $_
    $message = ConvertTo-OneLine -Text $errorRecord.Exception.Message
    if ($message -notmatch 'Nothing was (sent|written)') { $message += ' Nothing was written.' }
    [pscustomobject]@{ Project = $config.Name; Status = Get-D365ErrorStatus -ErrorRecord $errorRecord; Note = $message }
    Save-D365Usage -ErrorRecord $errorRecord
    return
}
$row
Save-D365Usage -Result $row
