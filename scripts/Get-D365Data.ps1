#Requires -Version 7.4
<#
.SYNOPSIS
    Reads rows of one F&O entity (OData), Dataverse table (Web API) or Business Central entity (API). Read-only.
.DESCRIPTION
    Shows a summary and then one line of JSON for each row. Without -Select, it shows only the field names.
    Nothing is saved unless you use -Save. For Dataverse, it first checks that the name is a table. It never signs in.
    It reads in pages until it has -Top rows. "MoreRows: yes" means that some of the matching rows aren't in the result.
    Status "incomplete" means that a later page wasn't read, or that the time for pages (6 minutes) was over: the rows
    already read are shown, and the note says why.
.PARAMETER Environment
    The name of the environment in d365-project.json. There is no default.
.PARAMETER Where
    Conditions, separated by semicolons. All of them must match. Each one is '<field> <operator> <type>:<value>'.
    Operators: eq, ne, gt, ge, lt, le, contains, startswith. Types: text, number, date, datetime, guid, bool, and
    enum (only F&O, for example enum:NoYes.Yes). Use null without a type. A date is a whole day in UTC.
    Empty text is 'Name eq text:' (nothing after the colon), only with eq and ne. It isn't the same as null.
.PARAMETER Company
    F&O: one company, such as usmf. For all companies that the account can read, use -AllCompanies.
    Business Central: the exact name or the ID of one company. Read the entity companies, without -Company, to see them.
.PARAMETER Api
    Business Central only. Default: Microsoft's standard API, v2.0. For another API, use publisher/group/version, such as
    contoso/sales/v1.0. For pages and queries that are published as web services, use ODataV4.
.PARAMETER Save
    Saves the rows in d365-skills/data in the user's local application data and shows only the summary. Needed for more than 50 rows.
.PARAMETER PageSize
    Rows in one request, up to 1000 (the default). Each request has 2 minutes. Use a smaller page if one request is too slow.
.EXAMPLE
    .\Get-D365Data.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -System FinanceOperations -Entity CustomersV3 -Company usmf -Top 1
    Shows the field names.
.EXAMPLE
    .\Get-D365Data.ps1 -ProjectFolder C:\CodeRepo\Contoso -Environment UAT -System Dataverse -Entity accounts -Select 'name,accountnumber' -Where 'name contains text:pump; createdon ge date:2026-01-01'
.EXAMPLE
    .\Get-D365Data.ps1 -ProjectFolder C:\CodeRepo\Fabrikam -Environment 'BC UAT' -System BusinessCentral -Entity customers -Company 'CRONUS USA, Inc.' -Select 'number,displayName'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Environment,
    [Parameter(Mandatory)][ValidateSet('FinanceOperations', 'Dataverse', 'BusinessCentral')][string]$System,
    [Parameter(Mandatory)][string]$Entity,
    [string[]]$Select = @(),
    [string]$Where,
    [string[]]$OrderBy = @(),
    [ValidateRange(1, 50000)][int]$Top = 20,
    [string]$Company,
    [switch]$AllCompanies,
    [string]$Api,
    [switch]$Count,
    [switch]$Save,
    [ValidateRange(1, 1000)][int]$PageSize = 1000,
    [string]$ProjectFolder = (Get-Location).ProviderPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

if ($Top -gt 50 -and -not $Save) { throw 'To read more than 50 rows, use -Save. Nothing was sent.' }
$config = Get-D365ProjectConfig -Path $ProjectFolder
# With "pwsh -File", a list is one value with commas.
$query = @{
    Entity = $Entity; Top = $Top; AllCompanies = $AllCompanies; Count = $Count; PageSize = $PageSize
    Select = @($Select | ForEach-Object { $_ -split ',' } | ForEach-Object Trim | Where-Object { $_ })
    OrderBy = @($OrderBy | ForEach-Object { $_ -split ',' } | ForEach-Object Trim | Where-Object { $_ })
    Where = @($Where -split ';' | ForEach-Object Trim | Where-Object { $_ })
}
if ($Company) { $query.Company = $Company }
if ($Api) { $query.Api = $Api }
$result = Get-D365DataRow -Config $config -Environment $Environment -System $System -Query $query `
    -MaxValueLength ($Save ? 0 : 2000) -Save:$Save

# An incomplete read has rows: the pages before the one that failed.
$isRead = $result.Status -in 'ok', 'incomplete'
$companyText = if ($System -eq 'Dataverse') { 'not used in Dataverse' }
elseif ($result.Company) { $result.Company }
elseif ($Company) { ConvertTo-OneLine -Text $Company }
elseif ($AllCompanies) { 'all that this account can read' }
else { 'not chosen' }
$file = ''
if ($isRead -and $Save) {
    $folder = Get-D365DataFolder -Name 'data'
    $null = New-Item -ItemType Directory -Path $folder -Force
    $file = Join-Path $folder "data-$(Get-Date -Format 'yyyyMMdd-HHmmss-fff').json"
    $header = [ordered]@{
        project = $config.Name; environment = $result.Environment; type = $result.Type; host = $result.Host
        entity = $result.Entity; api = $Api; where = $query.Where; company = $companyText; readAs = $result.ReadAs
        readAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz'); status = $result.Status; note = $result.Note
        pages = $result.Pages; moreRows = $result.HasMore; total = $result.Total
    } | ConvertTo-Json -Depth 3 -Compress
    # The rows are added as text, so that their values don't change.
    "{`"query`":$header,`n`"rows`":[`n$($result.Rows -join ",`n")`n]}`n" |
        Set-Content -LiteralPath $file -Encoding utf8NoBOM -NoNewline
}
[pscustomobject]@{
    Project = $config.Name; Environment = $result.Environment; Type = $result.Type; System = $System
    Host = $result.Host; Entity = ConvertTo-OneLine -Text $result.Entity; Company = $companyText
    ReadAs = $result.ReadAs; ReadAt = $result.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz')
    Status = $result.Status; Note = ConvertTo-OneLine -Text $result.Note
    Rows = $isRead ? $result.Rows.Count : 'not read'
    MoreRows = $isRead ? ($result.HasMore ? 'yes' : 'no') : 'not read'
    Total = $isRead ? $result.Total : 'not read'
    Pages = $isRead ? $result.Pages : 'not read'
    Fields = $query.Select.Count -gt 0 ? '' : ($result.Fields -join ', ')
    File = $file
}
if ($isRead -and -not $Save -and $query.Select.Count -gt 0) { $result.Rows }
Save-D365Usage -Result $result
