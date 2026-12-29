#Requires -Version 7.4
<#
.SYNOPSIS
    Searches work items in the Azure DevOps projects of one project folder. Read-only.
.DESCRIPTION
    All filters must match. -Text uses the Azure DevOps search service (almsearch.dev.azure.com), and also looks for
    parts of titles and tags. If the service isn't available, the script uses slower queries (WIQL) for the text
    fields. The script builds all requests; raw WIQL is not accepted.
    It shows a summary of each Azure DevOps project, then the newest matches, and saves all matches as Markdown.
    Snippets shows up to 3 short parts of the item with the search words, so you don't need to read every item.
    They come from the search index: they don't show every match and can be out of date. Some matches have none.
    "Nothing found" is reliable only if the status is ok.
.PARAMETER Text
    Up to 100 characters. The search service finds items with all the words, in any order. Without it, the words
    must be next to each other. For the beginning of a word, put * at its end, such as invoic*.
    Other search syntax, such as quotes, OR and NOT, is ignored.
.PARAMETER Type
    One or more work item types, as a list or as one value with commas. The same for -State and -Tag.
    A type or state that the Azure DevOps project doesn't have is an error.
.PARAMETER State
    open, closed or any (default: any), or one or more state names, such as Active, New.
    open and closed use the state category for each work item type.
.PARAMETER AssignedTo
    Part of a name or email address, "me" (the account that reads Azure DevOps), or "nobody".
.PARAMETER Tag
    Complete tags. All of them must match.
.PARAMETER ChangedSince
    First day, yyyy-MM-dd, in this computer's time zone. The same for -CreatedSince.
.PARAMETER Iteration
    Iteration path, such as "D365\Sprint 12". Includes the iterations below it. The same for -Area.
.PARAMETER Parent
    Only the children of this work item, such as the Tasks under a User Story. One number.
.PARAMETER AdoProject
    Only this Azure DevOps project (name or organization/project). Default: all in d365-project.json.
.PARAMETER First
    How many matches to show. The saved file has all of them.
.EXAMPLE
    .\Find-AdoWorkItem.ps1 -ProjectFolder C:\CodeRepo\Contoso -Text 'sales invoice' -State open
.EXAMPLE
    .\Find-AdoWorkItem.ps1 -ProjectFolder C:\CodeRepo\Contoso -Type Bug -AssignedTo me -ChangedSince 2026-01-01
.EXAMPLE
    .\Find-AdoWorkItem.ps1 -ProjectFolder C:\CodeRepo\Contoso -Parent 123
#>
[CmdletBinding()]
param(
    [string]$ProjectFolder = (Get-Location).ProviderPath,
    [string]$Text,
    [string[]]$Type,
    [string[]]$State,
    [string]$AssignedTo,
    [string[]]$Tag,
    [string]$ChangedSince,
    [string]$CreatedSince,
    [string]$Iteration,
    [string]$Area,
    [string]$Parent,
    [string]$AdoProject,
    [ValidateRange(1, 19000)][int]$MaxResults = 1000,
    [ValidateRange(1, 200)][int]$First = 20,
    [string]$OutFile,
    [switch]$Force
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$filterNames = 'Text', 'Type', 'State', 'AssignedTo', 'Tag', 'ChangedSince', 'CreatedSince', 'Iteration', 'Area', 'Parent'
$used = @($filterNames | Where-Object { $PSBoundParameters.ContainsKey($_) })
if ($used.Count -eq 0) { throw "Use at least one filter: $(($filterNames | ForEach-Object { "-$_" }) -join ', ')." }
foreach ($name in $used) {
    if (@($PSBoundParameters[$name] | Where-Object { -not "$_".Trim() }).Count -gt 0) { throw "-$name is empty." }
}

$config = Get-D365ProjectConfig -Path $ProjectFolder
$entries = @(Select-AdoEntry -Config $config -Name $AdoProject)
# -Parent is passed only when it is used, because an empty one is an error.
$parentFilter = @{}
if ($PSBoundParameters.ContainsKey('Parent')) { $parentFilter.Parent = $Parent }
$filter = New-WorkItemFilter -Type $Type -State $State -AssignedTo $AssignedTo -Tag $Tag -ChangedSince $ChangedSince `
    -CreatedSince $CreatedSince -Iteration $Iteration -Area $Area @parentFilter

if (-not $OutFile) {
    $folder = Get-D365DataFolder -Name 'work-items'
    $OutFile = Join-Path $folder "search-$(Get-Date -Format 'yyyyMMdd-HHmmss-fff').md"
}
$OutFile = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutFile)
if ((Test-Path -LiteralPath $OutFile) -and -not $Force) { throw "The file already exists: $OutFile. Use -Force to replace it." }

$results = @(foreach ($entry in $entries) {
        Find-ProjectWorkItem -Config $config -Entry $entry -Filter $filter -Text $Text -MaxResults $MaxResults
    })
$description = ($used | ForEach-Object { "${_}: $(@($PSBoundParameters[$_]) -join ', ')" }) -join '; '
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $OutFile) -Force
ConvertTo-SearchMarkdown -Result $results -Description $description |
    Set-Content -LiteralPath $OutFile -Encoding utf8NoBOM -NoNewline

foreach ($result in $results) {
    [pscustomobject]@{
        Kind = 'Summary'; AzureDevOps = $result.AdoProject; ReadAs = $result.ReadAs; Status = $result.Status
        Found = if ($null -ne $result.Items) { $result.Items.Count } else { 'not searched' }
        Note = ConvertTo-OneLine -Text $result.Message
    }
}
$shown = @($results | Where-Object { $null -ne $_.Items } | ForEach-Object {
        $adoProjectName = $_.AdoProject
        $_.Items | Select-Object @{ n = 'Kind'; e = { 'Match' } }, @{ n = 'AzureDevOps'; e = { $adoProjectName } },
        Id, @{ n = 'Type'; e = { ConvertTo-OneLine -Text $_.Type } }, @{ n = 'Title'; e = { ConvertTo-OneLine -Text $_.Title } },
        @{ n = 'State'; e = { ConvertTo-OneLine -Text $_.State } },
        @{ n = 'AssignedTo'; e = { ConvertTo-OneLine -Text $_.AssignedTo } }, ChangedDate,
        @{ n = 'MatchedIn'; e = { ConvertTo-OneLine -Text $_.MatchedIn } },
        @{ n = 'Snippets'; e = {
                ($_.Snippets | ForEach-Object { "[$(ConvertTo-OneLine -Text $_.Field)] $(ConvertTo-OneLine -Text $_.Text)" }) -join ' | ' }
        }, Url
    } | Sort-Object -Property ChangedDate -Descending | Select-Object -First $First)
$shown
$total = ($results | Where-Object { $null -ne $_.Items } | ForEach-Object { $_.Items.Count } | Measure-Object -Sum).Sum
$problems = @($results | Where-Object Status -NE 'ok' | ForEach-Object {
        "$($_.AdoProject) ($(if ($null -eq $_.Items) { "not searched: $($_.Status)" } else { $_.Status }))" })
$message = if (@($results | Where-Object { $null -ne $_.Items }).Count -eq 0) { "Nothing was searched. Details: $OutFile" }
else { "Shown: $($shown.Count) of $([int]$total). All matches that were read: $OutFile" }
if ($problems.Count -gt 0) { $message += "`nNot complete: $($problems -join ', ')" }
Write-Information -InformationAction Continue -MessageData $message
Save-D365Usage -Result $results
