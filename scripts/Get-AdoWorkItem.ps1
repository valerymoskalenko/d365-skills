#Requires -Version 7.4
<#
.SYNOPSIS
    Reads one or more work items completely: fields, all comments, links, attachment names and history. Read-only.
.DESCRIPTION
    Saves each work item as Markdown and shows a summary of each one. Attachments are listed, not downloaded.
    Reading several items in one command is faster than one command for each item. Check the status of each item.
    If the link itself names another organization or project, it is refused before anything is sent.
    If only the answer shows that the item is in another project, its content isn't shown or saved.
.PARAMETER Id
    Up to 20 work item numbers, as a list or as one value with commas. If d365-project.json has several
    Azure DevOps projects, also use -AdoProject.
.PARAMETER Link
    Work item link, copied from the browser.
.PARAMETER MaxTextLength
    The longest text to show for each field and comment. Longer text is cut with a visible note.
.PARAMETER OutFile
    Only for one work item. Default: one file for each item in d365-skills/work-items in the user's local application data.
.EXAMPLE
    .\Get-AdoWorkItem.ps1 -ProjectFolder C:\CodeRepo\Contoso -Id 123
.EXAMPLE
    .\Get-AdoWorkItem.ps1 -ProjectFolder C:\CodeRepo\Contoso -Id 123,124,130
.EXAMPLE
    .\Get-AdoWorkItem.ps1 -ProjectFolder C:\CodeRepo\Contoso -Link 'https://dev.azure.com/contoso/D365/_workitems/edit/123'
#>
[CmdletBinding(DefaultParameterSetName = 'Id')]
param(
    # Text, not numbers: PowerShell reads the text "1,2,3" as the number 123, which would be another work item.
    [Parameter(Mandatory, ParameterSetName = 'Id')][string[]]$Id,
    [Parameter(Mandatory, ParameterSetName = 'Link')][string]$Link,
    [string]$ProjectFolder = (Get-Location).ProviderPath,
    [Parameter(ParameterSetName = 'Id')][string]$AdoProject,
    [ValidateRange(100, 1000000)][int]$MaxTextLength = 20000,
    [string]$OutFile,
    [switch]$Force
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$config = Get-D365ProjectConfig -Path $ProjectFolder
if ($PSCmdlet.ParameterSetName -eq 'Link') {
    $target = ConvertFrom-WorkItemLink -Link $Link
    $itemIds = @($target.Id)
    $entries = @(Select-AdoEntry -Config $config -Organization $target.Organization -Project $target.Project)
} else {
    $itemIds = @($Id | ForEach-Object { $_ -split ',' } | ForEach-Object Trim | ForEach-Object {
            if ($_ -notmatch '^[0-9]{1,9}$' -or [int]$_ -eq 0) {
                throw "'$_' isn't a work item number. Use for example -Id 123 or -Id 123,124. Nothing was sent."
            }
            [int]$_
        } | Select-Object -Unique)
    if ($itemIds.Count -gt 20) { throw "Use up to 20 work items in one command, not $($itemIds.Count). Nothing was sent." }
    $entries = @(Select-AdoEntry -Config $config -Name $AdoProject)
}
if ($entries.Count -gt 1) {
    $names = ($entries | ForEach-Object { "$($_.Organization)/$($_.Project)" }) -join ', '
    throw "Several Azure DevOps projects match: $names. Use -Id with -AdoProject 'organization/project'. Nothing was sent."
}

# Check the output paths before the slow part.
if ($OutFile -and $itemIds.Count -gt 1) { throw '-OutFile works only with one work item. Nothing was sent.' }
$outFiles = @{}
$folder = if ($OutFile) { '' } else { Get-D365DataFolder -Name 'work-items' }
$timeStamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
foreach ($itemId in $itemIds) {
    $path = if ($OutFile) { $OutFile } else { Join-Path $folder "work-item-$itemId-$timeStamp.md" }
    $path = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($path)
    if ((Test-Path -LiteralPath $path) -and -not $Force) { throw "The file already exists: $path. Use -Force to replace it." }
    $outFiles["$itemId"] = $path
}

# A pipeline, so that each item is saved as soon as it is read. If the command is stopped, the earlier files stay.
$statuses = [System.Collections.Generic.List[string]]::new()
Get-ProjectWorkItem -Config $config -Entry $entries[0] -Id $itemIds | ForEach-Object {
    $result = $_
    $statuses.Add([string]$result.Status)
    # Every row has the same properties. Otherwise Format-Table would hide some of them if the first item failed.
    $summary = [ordered]@{
        Id = $result.Id; AzureDevOps = $result.AdoProject; ReadAs = $result.ReadAs; Status = $result.Status
        Note = ConvertTo-OneLine -Text $result.Message
        Type = ''; Title = ''; State = ''; AssignedTo = ''
        Comments = 'not read'; Links = 'not read'; Attachments = 'not read'; Url = ''; File = ''
    }
    if ($null -ne $result.Item) {
        $path = $outFiles["$($result.Id)"]
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force
        ConvertTo-WorkItemMarkdown -Result $result -MaxTextLength $MaxTextLength |
            Set-Content -LiteralPath $path -Encoding utf8NoBOM -NoNewline
        $summary.Type = ConvertTo-OneLine -Text $result.Item.Type
        $summary.Title = ConvertTo-OneLine -Text $result.Item.Title
        $summary.State = ConvertTo-OneLine -Text $result.Item.State
        $summary.AssignedTo = ConvertTo-OneLine -Text $result.Item.AssignedTo
        $summary.Comments = "$($result.Item.Comments.Count) of $($result.Item.CommentTotal ?? 'unknown')"
        $summary.Links = $result.Item.Links.Count
        $summary.Attachments = $result.Item.Attachments.Count
        $summary.Url = $result.Item.Url
        $summary.File = $path
    }
    [pscustomobject]$summary
}
Save-D365Usage -Result $statuses
