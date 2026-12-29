#Requires -Version 7.4
<#
.SYNOPSIS
    Reports open and recently changed Azure DevOps work items for one project folder or many. Read-only.
.DESCRIPTION
    -Root reads every active project folder directly under a root folder (folders with d365-project.json).
    -ProjectFolder reads one project. Each project uses its own tenant, account and network rules.
    The script never switches to another account when one doesn't work.
    The script never starts a sign-in. A project that can't be read is listed with the reason.
    The full report is saved as Markdown; the script returns a short summary for each project.
.PARAMETER Project
    With -Root: only these projects (folder names or names from d365-project.json, not case-sensitive), as a list
    or as one value with commas. A project named here is read even when "active" is false.
.PARAMETER Days
    The last N x 24 hours. Default: 7.
.PARAMETER ThisWeek
    From the first day of this week (see -WeekStart) until now.
.PARAMETER Since
    First day, yyyy-MM-dd. Add -Until for the last day (included).
.PARAMETER TimeZoneId
    Time zone for dates and for the start of the week. Default: this computer's time zone.
.PARAMETER IncludeCommentText
    Adds comment text. Without it, the report shows only the number of comments.
.PARAMETER OutFile
    Default: d365-skills/reports in the user's local application data (Windows: %LOCALAPPDATA%, macOS:
    ~/Library/Application Support). A report about several projects can't be saved in a project folder.
.EXAMPLE
    .\Get-AdoReport.ps1 -Root C:\CodeRepo
.EXAMPLE
    .\Get-AdoReport.ps1 -Root C:\CodeRepo -Project Contoso, Fabrikam -ThisWeek
.EXAMPLE
    .\Get-AdoReport.ps1 -ProjectFolder C:\CodeRepo\Contoso -Since 2026-01-01 -Until 2026-01-31
#>
[CmdletBinding(DefaultParameterSetName = 'One')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Many')][string]$Root,
    [Parameter(ParameterSetName = 'Many')][string[]]$Project,
    [Parameter(ParameterSetName = 'One')][string]$ProjectFolder = (Get-Location).ProviderPath,
    [ValidateRange(1, 366)][int]$Days = 7,
    [switch]$ThisWeek,
    [string]$Since,
    [string]$Until,
    [DayOfWeek]$WeekStart = 'Monday',
    [string]$TimeZoneId,
    [ValidateRange(1, 19000)][int]$MaxOpen = 2000,
    [ValidateRange(1, 5000)][int]$MaxChanged = 500,
    [switch]$IncludeCommentText,
    [string]$OutFile,
    [switch]$Force
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'D365Skills.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'AdoReport.psm1') -Force
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

$periodOptions = @($PSBoundParameters.ContainsKey('Days'), [bool]$ThisWeek, [bool]($Since -or $Until)) -eq $true
if ($periodOptions.Count -gt 1) { throw 'Use only one of -Days, -ThisWeek or -Since/-Until.' }
$timeZone = if ($TimeZoneId) { [TimeZoneInfo]::FindSystemTimeZoneById($TimeZoneId) } else { [TimeZoneInfo]::Local }
$window = Get-ReportWindow -Days $Days -ThisWeek:$ThisWeek -Since $Since -Until $Until `
    -WeekStart $WeekStart -TimeZone $timeZone

$rows = [System.Collections.Generic.List[object]]::new()
$targets = [System.Collections.Generic.List[object]]::new()
$projectFolders = [System.Collections.Generic.List[string]]::new()
$foldersWithoutConfig = 0
$inactiveCount = 0

if ($PSCmdlet.ParameterSetName -eq 'Many') {
    $found = @(Find-D365Project -Root $Root)
    foreach ($item in $found) { $projectFolders.Add($item.Folder) }
    $allFolders = @(Get-ChildItem -LiteralPath $Root -Directory)
    $foldersWithoutConfig = $allFolders.Count - $found.Count

    $selected = [System.Collections.Generic.List[object]]::new()
    if ($Project) {
        $findProject = { param([string]$Name) $found | Where-Object { $_.FolderName -eq $Name -or ($_.Config -and $_.Config.Name -eq $Name) } }
        # With "pwsh -File", a list is one value with commas. A name that has a comma itself is tried first as it is.
        $names = foreach ($name in $Project) {
            if ($name.Contains(',') -and @(& $findProject $name).Count -eq 0) {
                $name -split ',' | ForEach-Object Trim | Where-Object { $_ }
            } else { $name }
        }
        foreach ($name in ($names | Select-Object -Unique)) {
            $hits = @(& $findProject $name)
            if ($hits.Count -eq 0) {
                $reason = if ($allFolders.Name -contains $name) {
                    'The folder has no d365-project.json. Create one with the project-setup skill.'
                } else { "No such project under $Root." }
                $rows.Add((New-ReportRow -Name $name -Status 'not-configured' -Message $reason))
            }
            foreach ($hit in $hits) { if (-not $selected.Contains($hit)) { $selected.Add($hit) } }
        }
    } else {
        foreach ($item in $found) {
            if ($item.Config -and -not $item.Config.Active) { $inactiveCount++ } else { $selected.Add($item) }
        }
    }
    foreach ($item in $selected) {
        if ($item.Config) { $targets.Add($item.Config) }
        else {
            $rows.Add((New-ReportRow -Name $item.FolderName -Folder $item.Folder -Status 'config-error' -Message $item.Error))
        }
    }
} else {
    $config = Get-D365ProjectConfig -Path $ProjectFolder
    $projectFolders.Add($config.Folder)
    $targets.Add($config)
}
if ($targets.Count -eq 0 -and $rows.Count -eq 0) {
    throw 'No projects to read: no active project folder with d365-project.json was found.'
}

# Check the output path before the slow part.
if (-not $OutFile) {
    $reportFolder = Get-D365DataFolder -Name 'reports'
    $OutFile = Join-Path $reportFolder "ado-report-$(Get-Date -Format 'yyyyMMdd-HHmmss').md"
}
$OutFile = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OutFile)
if (($targets.Count + $rows.Count) -gt 1) {
    foreach ($folder in $projectFolders) {
        $prefix = $folder.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        if ($OutFile.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "A report about several projects can't be saved in a project folder: $folder"
        }
    }
}
if ((Test-Path -LiteralPath $OutFile) -and -not $Force) { throw "The file already exists: $OutFile. Use -Force to replace it." }

$alreadyRead = @{}   # "organization/project" -> name of the project that was read first
foreach ($config in $targets) {
    if ($config.AzureDevOps.Count -eq 0) {
        $rows.Add((New-ReportRow -Name $config.Name -Folder $config.Folder -Status 'not-configured' `
                    -Message 'd365-project.json has no azureDevOps entries.'))
        continue
    }
    foreach ($entry in $config.AzureDevOps) {
        $key = "$($entry.Organization)/$($entry.Project)".ToLowerInvariant()
        if ($alreadyRead.ContainsKey($key)) {
            $rows.Add((New-ReportRow -Name $config.Name -Folder $config.Folder -Status 'duplicate' `
                        -AdoProject "$($entry.Organization)/$($entry.Project)" `
                        -Message "Already read for $($alreadyRead[$key]); not counted twice."))
            continue
        }
        Write-Verbose "Reading $key"
        $row = Get-AdoProjectReport -Config $config -Entry $entry -Window $window -MaxOpen $MaxOpen `
            -MaxChanged $MaxChanged -IncludeCommentText:$IncludeCommentText
        if ($null -ne $row.Open) { $alreadyRead[$key] = $config.Name }
        $rows.Add($row)
    }
}

$null = New-Item -ItemType Directory -Path (Split-Path -Parent $OutFile) -Force
ConvertTo-AdoReportMarkdown -Report $rows.ToArray() -Window $window |
    Set-Content -LiteralPath $OutFile -Encoding utf8NoBOM -NoNewline

foreach ($row in $rows) {
    $wasRead = $null -ne $row.Open
    [pscustomobject]@{
        Project = $row.Name; AzureDevOps = $row.AdoProject; Status = $row.Status
        ReadAs = if ($wasRead) { $row.Account } else { '' }
        Open = if ($wasRead) { $row.Open.Count } else { 'not read' }
        New = if ($wasRead) { @($row.Changed | Where-Object IsNew).Count } else { 'not read' }
        Closed = if ($wasRead) { @($row.Changed | Where-Object IsClosed).Count } else { 'not read' }
        AllChanged = if ($wasRead) { $row.Changed.Count } else { 'not read' }
        OpenSummary = if ($wasRead) { Get-OpenSummary -Item $row.Open } else { 'not read' }
        Note = $row.Message
    }
}
Write-Information -InformationAction Continue -MessageData (
    "Period: {0} (UTC {1:yyyy-MM-dd HH:mm} to {2:yyyy-MM-dd HH:mm})" -f $window.Label, $window.Start, $window.End)
if ($PSCmdlet.ParameterSetName -eq 'Many') {
    Write-Information -InformationAction Continue -MessageData (
        "Skipped under ${Root}: $inactiveCount inactive project(s), $foldersWithoutConfig folder(s) without d365-project.json")
}
$appendix = Select-String -LiteralPath $OutFile -Pattern '^# Appendix: open work items$' | Select-Object -First 1
Write-Information -InformationAction Continue -MessageData (
    "Full report: $OutFile (the list of open items starts on line $($appendix.LineNumber))")
Save-D365Usage -Result $rows
