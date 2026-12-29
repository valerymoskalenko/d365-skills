#Requires -Version 7.4
<#
.SYNOPSIS
    Gives one person access to one environment, one change at a time: assigns one security role to one user in
    Dataverse or F&O, adds one person to a Dataverse environment, or creates one F&O user, from a draft file.
.DESCRIPTION
    Preview (-DraftFile): reads only. It finds the person exactly, reads the present roles and the role, saves the
    draft, and shows the environment with its type, the person, the present roles, the change, the warnings, how to
    undo it, the draft hash and the word for -Execute. It sends no write request.
    The preview also compares the environment with the Power Platform (its type, and that the addresses of
    d365-project.json belong to it) and, for a role, the user with the account in Microsoft Entra. Both use the account
    in access.environmentAdmin. What couldn't be checked is in Warning, as NOT CHECKED.
    Execute (-Draft <hash> -Execute '<word>'): only after the user's yes to the preview. The script reads the saved
    draft, reads everything again, and stops if anything isn't as in the preview. Then it sends one request without
    retries, and reads the result back.
    List (-Person and -LikePerson): "the same roles as Alex". It only lists the roles of the other person, and which
    of them the person has. It saves no draft and writes nothing: each role is its own change.
    It never removes a role, never disables or deletes a user, and never changes a team, a group or a license.
    The F&O requests are not documented by Microsoft: the preview says so in Documented.

    Status:
    - preview: nothing was written.
    - duplicate: the person has the role already, or the user exists already. Nothing was written.
    - refused: the plugin doesn't change this user: disabled, an application user or a support user.
    - several-found, not-found: the person or the role wasn't found exactly. Nothing was written.
    - state-changed: something isn't as in the preview any more. Nothing was written. Make a new preview.
    - done: the service accepted it. Verified shows whether the read-back found it.
    - rejected: the service refused it. Nothing was written.
    - unknown: no clear answer. It may have been written. Don't send it again: make a new preview to check.
    - Any other status is an error, and nothing was written.
.PARAMETER DraftFile
    A JSON file with one of these:
    {"operation":"dataverseRoleAssign","environment":"UAT","person":"megan@contoso.com","role":"Salesperson"}
    {"operation":"dataverseUserAdd","environment":"UAT","person":"megan@contoso.com"}
    {"operation":"foRoleAssign","environment":"UAT","person":"megan@contoso.com","role":"Accountant"}
    {"operation":"foUserCreate","environment":"UAT","person":"megan@contoso.com","userId":"megan","userName":"Megan Bowen",
     "company":"USMF","homeDomain":"fabrikam.com"}
    "environment" is the name in d365-project.json. "person" is the sign-in name. For a role, it can also be the object ID
    in Microsoft Entra (Dataverse) or the F&O user ID. "homeDomain" is only for a guest.
.PARAMETER Execute
    The exact word of the draft's operation, in this case: AccessDataverseRoleAssign, AccessDataverseUserAdd,
    AccessFoRoleAssign or AccessFoUserCreate. The preview shows it as ExecuteWord.
.PARAMETER LikePerson
    The other person, whose roles are listed. With -Person, -Environment and -System.
.EXAMPLE
    .\Invoke-D365AccessChange.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -DraftFile 'C:\Temp\draft.json'
.EXAMPLE
    .\Invoke-D365AccessChange.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -Draft '<64 characters>' -Execute 'AccessDataverseRoleAssign'
.EXAMPLE
    .\Invoke-D365AccessChange.ps1 -ProjectFolder 'C:\CodeRepo\Contoso' -Environment 'UAT' -System Dataverse -Person 'megan@contoso.com' -LikePerson 'alex@contoso.com'
#>
[CmdletBinding(DefaultParameterSetName = 'Preview')]
param(
    [Parameter(Mandatory)][string]$ProjectFolder,
    [Parameter(Mandatory, ParameterSetName = 'Preview')][string]$DraftFile,
    [Parameter(Mandatory, ParameterSetName = 'Execute')][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Draft,
    [Parameter(Mandatory, ParameterSetName = 'Execute')]
    [ValidateSet('AccessDataverseRoleAssign', 'AccessDataverseUserAdd', 'AccessFoRoleAssign', 'AccessFoUserCreate', IgnoreCase = $false)][string]$Execute,
    [Parameter(Mandatory, ParameterSetName = 'List')][string]$Environment,
    [Parameter(Mandatory, ParameterSetName = 'List')][ValidateSet('Dataverse', 'FinanceOperations')][string]$System,
    [Parameter(Mandatory, ParameterSetName = 'List')][string]$Person,
    [Parameter(Mandatory, ParameterSetName = 'List')][string]$LikePerson
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($module in 'D365Skills', 'DataRead', 'DataverseFlow', 'EnvironmentInfo', 'UserAccess', 'ChangeDraft', 'AccessChange') { Import-Module (Join-Path $PSScriptRoot "$module.psm1") -Force }
Start-D365Usage -Script $PSCommandPath
trap { if (Get-Command Save-D365Usage -ErrorAction Ignore) { Save-D365Usage -ErrorRecord $_ }; break }

# One full path for the whole run. PowerShell and .NET can have different current folders, so a relative path
# could otherwise mean one folder for the configuration and another one in the saved draft.
$ProjectFolder = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($ProjectFolder)
$config = Get-D365ProjectConfig -Path $ProjectFolder
if ($PSCmdlet.ParameterSetName -eq 'List') {
    $list = Get-AccessRoleList -Config $config -Environment $Environment -System $System -Person $Person -LikePerson $LikePerson
    [pscustomobject][ordered]@{
        Project = $config.Name; Environment = $list.Environment; Person = $list.Person; LikePerson = $list.LikePerson; ReadAs = $list.ReadAs
        ReadAt = $list.ReadAt.ToString('yyyy-MM-dd HH:mm:ss zzz'); Status = $list.Status; Note = ConvertTo-OneLine -Text $list.Note
    }
    $list.Roles
    Save-D365Usage -Result $list
    return
}
$folder = Get-AccessChangeDraftFolder
try {
    if ($PSCmdlet.ParameterSetName -eq 'Execute') {
        $row = Complete-AccessChange -Config $config -ProjectFolder $ProjectFolder -Hash $Draft -Folder $folder -Execute $Execute
    } else {
        $row = New-AccessChangeDraft -Config $config -Content (Read-AccessChangeInput -Path $DraftFile) -ProjectFolder $ProjectFolder -Folder $folder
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
