#Requires -Version 7.4
<#
.SYNOPSIS
    Creates or updates one Azure DevOps pull request, starts one run of a build or YAML pipeline, or creates one
    classic release from one exact build, from a draft file.
.DESCRIPTION
    Preview (-DraftFile): reads the project only. It checks the draft, reads the branches, the pull request, the
    pipeline or the build, and what the change would deploy and start. It saves the draft and shows everything, the
    account, the draft hash and the word for -Execute. It sends no write request.
    Execute (-Draft <hash> -Execute '<word>'): only after the user's yes to the preview. The script reads the saved
    draft, reads everything again, and stops if anything isn't as in the preview. Then it sends one request without
    retries, and reads the result back.
    It never approves, votes, completes, abandons, sets auto-complete, bypasses a policy or approves a stage.

    Status:
    - preview: nothing was written.
    - duplicate: the same change exists already, or appeared after the preview. Nothing was written.
    - state-changed: something isn't as in the preview any more. Nothing was written. Make a new preview.
    - done: Azure DevOps accepted it. Verified shows whether the read-back matched.
    - rejected: Azure DevOps refused it. Nothing was written.
    - unknown: no clear answer. It may have been written. Don't send it again before you check.
    - Any other status is an error, and nothing was written.
.PARAMETER DraftFile
    A JSON file with one of these:
    {"operation":"pullRequestCreate","repository":"...","source":"feature/x","target":"main","title":"...",
     "description":"Markdown","draft":true,"workItems":[123],"reviewers":["ana@contoso.com"]}
    {"operation":"pullRequestUpdate","pullRequest":35,"title":"...","description":"...","target":"main","draft":false}
    {"operation":"pipelineRun","pipeline":12,"branch":"main","parameters":{"name":"value"},"stagesToSkip":["Deploy_PROD"]}
    {"operation":"releaseCreate","releaseDefinition":5,"build":1234,"description":"..."}
    Each can have "adoProject":"organization/project" if the folder has several Azure DevOps projects.
.PARAMETER Execute
    The exact word of the draft's operation, in this case: AdoPullRequestCreate, AdoPullRequestUpdate, AdoPipelineRun
    or AdoReleaseCreate. The preview shows it as ExecuteWord.
.EXAMPLE
    .\Invoke-AdoChange.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -DraftFile 'C:\Temp\draft.json'
.EXAMPLE
    .\Invoke-AdoChange.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -Draft '<64 characters>' -Execute 'AdoPipelineRun'
#>
[CmdletBinding(DefaultParameterSetName = 'Preview')]
param(
    [Parameter(Mandatory)][string]$ProjectFolder,
    [Parameter(Mandatory, ParameterSetName = 'Preview')][string]$DraftFile,
    [Parameter(ParameterSetName = 'Preview')][string]$AdoProject,
    [Parameter(Mandatory, ParameterSetName = 'Execute')][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Draft,
    [Parameter(Mandatory, ParameterSetName = 'Execute')]
    [ValidateSet('AdoPullRequestCreate', 'AdoPullRequestUpdate', 'AdoPipelineRun', 'AdoReleaseCreate', IgnoreCase = $false)][string]$Execute
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'AdoReport', 'AdoWorkItem', 'AdoRun', 'AdoPullRequest', 'AdoDeploymentMap', 'ChangeDraft', 'AdoChange') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

# One full path for the whole run. PowerShell and .NET can have different current folders, so a relative path
# could otherwise mean one folder for the configuration and another one in the saved draft.
$ProjectFolder = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($ProjectFolder)
$config = Get-D365ProjectConfig -Path $ProjectFolder
$folder = Get-AdoChangeDraftFolder
try {
    if ($PSCmdlet.ParameterSetName -eq 'Execute') {
        $row = Complete-AdoChange -Config $config -ProjectFolder $ProjectFolder -Hash $Draft -Folder $folder -Execute $Execute
    } else {
        $content = Read-AdoChangeInput -Path $DraftFile
        $name = $AdoProject ? $AdoProject : $content.AdoProject
        $entries = @(Select-AdoEntry -Config $config -Name $name)
        if ($entries.Count -gt 1) {
            $names = ($entries | ForEach-Object { "$($_.Organization)/$($_.Project)" }) -join ', '
            throw "Several Azure DevOps projects match: $names. Add `"adoProject`": `"organization/project`" to the draft. Nothing was sent."
        }
        $row = New-AdoChangeDraft -Config $config -Entry $entries[0] -Content $content.Content -ProjectFolder $ProjectFolder -Folder $folder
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
