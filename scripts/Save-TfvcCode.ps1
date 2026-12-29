#Requires -Version 7.4
<#
.SYNOPSIS
    Saves one TFVC file, or a folder with everything below it, at one version into a new folder on this computer,
    for reading. Nothing changes in Azure DevOps, and no existing file is changed.
.DESCRIPTION
    It isn't "get latest": the copy belongs to no workspace, and Visual Studio doesn't know it.
    The destination is always a new or empty folder, never in the project folder and never in a TFVC workspace.
    Without -Destination, it is d365-skills/data/tfvc/<name>-C<changeset>-<time> in the user's local application
    data. The summary shows the full path. The files contain client code: delete them when they aren't needed.
    The number of files and the total size are checked against the limits before the first download.
.PARAMETER Path
    A file or folder below the project, such as Trunk/DEV/Metadata/ContosoExt, or a full path that starts with
    $/<project>.
.PARAMETER Version
    A changeset, such as C123. Default: the latest version.
.PARAMETER Destination
    The full path of a new or empty folder.
.PARAMETER MaxFiles
    The most files to save. Default 2000.
.PARAMETER MaxMegabytes
    The largest total size. Default 200.
.PARAMETER AdoProject
    Needed if d365-project.json has several Azure DevOps projects: name or organization/project.
.EXAMPLE
    .\Save-TfvcCode.ps1 -ProjectFolder C:\CodeRepo\Contoso -Path 'Trunk/DEV/Metadata/ContosoExt/ContosoExt/AxClass/ContosoPost.xml'
.EXAMPLE
    .\Save-TfvcCode.ps1 -ProjectFolder C:\CodeRepo\Contoso -Path 'Trunk/MAIN/Metadata/ContosoExt' -Version C123
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [string]$Version,
    [string]$Destination,
    [ValidateRange(1, 20000)][int]$MaxFiles = 2000,
    [ValidateRange(1, 2000)][int]$MaxMegabytes = 200,
    [string]$AdoProject,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'TfvcCode') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
$entries = @(Select-AdoEntry -Config $config -Name $AdoProject)
if ($entries.Count -gt 1) {
    $names = ($entries | ForEach-Object { "$($_.Organization)/$($_.Project)" }) -join ', '
    throw "Several Azure DevOps projects match: $names. Use -AdoProject 'organization/project'. Nothing was sent."
}
$entry = $entries[0]
$summary = [ordered]@{
    Project = $config.Name; AzureDevOps = "$($entry.Organization)/$($entry.Project)"; ReadAs = ''
    ReadAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = 'ok'; Note = ''
}
$session = $null
try {
    $destinationPath = $Destination ? $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Destination) : ''
    $session = New-AdoSession -Config $config -Entry $entry
    $summary.ReadAs = $session.Account
    $result = Save-TfvcItem -Session $session -Path $Path -Version $Version -Destination $destinationPath `
        -ProjectFolder (Split-Path -Parent $config.Path) -MaxFiles $MaxFiles -MaxMegabytes $MaxMegabytes
    foreach ($property in $result.PSObject.Properties) { $summary[$property.Name] = $property.Value }
} catch {
    $summary.Status = Get-D365ErrorStatus -ErrorRecord $_
    $summary.Note = ConvertTo-OneLine -Text $_.Exception.Message
    $summary.Saved = 'nothing'
} finally {
    if ($session) { Remove-AdoSession -Session $session }
}
[pscustomobject]$summary
Save-D365Usage -Result $summary
