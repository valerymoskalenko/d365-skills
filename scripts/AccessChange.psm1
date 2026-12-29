#Requires -Version 7.4
<#
    AccessChange - gives one person access to one environment, one change at a time: assign ONE security role to one
    user in Dataverse or F&O, add ONE person to a Dataverse environment, or create ONE F&O user. Approved by the
    maintainer on 2026-12-28. Import D365Skills, DataRead, DataverseFlow, EnvironmentInfo, UserAccess and ChangeDraft first.

    The steps are those of ChangeDraft.psm1: draft file -> preview that only reads (New-AccessChangeDraft) -> saved
    draft named by its hash -> Complete-AccessChange with the hash and the exact word of the operation -> everything
    is read again and must be as in the preview -> one request (Invoke-D365AccessWrite in D365Skills.psm1), never
    repeated -> read back.

    What it can never do, because no operation exists for it: remove a role, disable or delete a user, change a
    business unit, a team, a group or a license, create an account or invite a guest, or change two people or two
    roles with one yes. "The same roles as Alex" is only a list (Get-AccessRoleList).

    Documented and not documented:
    - Dataverse, a role: documented. https://learn.microsoft.com/power-apps/developer/data-platform/webapi/associate-disassociate-table-rows
    - Dataverse, a new user: documented as a read that adds the person. Microsoft decides whether it adds them:
      https://learn.microsoft.com/power-apps/developer/data-platform/aad-group-team#retrieve-a-user
    - F&O, a role and a new user: UNDOCUMENTED. Microsoft has no page about writing to the entities SystemUsers and
      SecurityUserRoles. The requests are the ones that the maintainer sent by hand with success in 2026. The preview
      and the text for the user say so. Microsoft documents no list of the F&O roles either, so the identifier of a
      role is read from a user who has the role already.

    Read with care, and said in the text for the user:
    - A person is found only by the exact sign-in name or object ID (F&O: sign-in name or user ID), never by a part
      of a name, and never as the first of several.
    - What a role allows is never read. A warning comes only for the administrator roles that are named here: in
      Dataverse by Microsoft's role template, so in every language, or by the English name; in F&O by the identifier or
      the English name. For every other role, the preview says that nobody checked what it allows.
    - "The signed-in account itself" is found by its object ID (Dataverse) and by comparing sign-in names, also in the
      form of a guest. The F&O fields that are read here have no object ID: an old sign-in name gets no warning.
    - The type and the addresses of the environment are compared with the Power Platform (Open-D365Environment in
      EnvironmentInfo.psm1, with the account in access.environmentAdmin). If the ID and an address of the entry belong to
      two environments, nothing is changed. If the service can't be read, or doesn't show an address, the change goes
      on and the preview says "not checked" at the start.
    - A user who gets a role is compared with the account in Microsoft Entra: in Dataverse by the object ID of the user
      row, in F&O by the sign-in name only. A deleted or disabled account is refused. If Microsoft Entra can't be
      read, the change goes on and the preview says so at the start.
    - For a new user, the license and the security group of the environment aren't checked here: Get-D365UserAccess does.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Kind = 'AccessChange'
$script:ExecuteWord = @{
    dataverseRoleAssign = 'AccessDataverseRoleAssign'; dataverseUserAdd = 'AccessDataverseUserAdd'; foRoleAssign = 'AccessFoRoleAssign'
    foUserCreate = 'AccessFoUserCreate'
}
$script:InputKeys = @{
    dataverseRoleAssign = 'operation', 'environment', 'person', 'role'
    dataverseUserAdd    = 'operation', 'environment', 'person'
    foRoleAssign        = 'operation', 'environment', 'person', 'role'
    foUserCreate        = 'operation', 'environment', 'person', 'userId', 'userName', 'company', 'homeDomain'
}
$script:System = @{ dataverseRoleAssign = 'Dataverse'; dataverseUserAdd = 'Dataverse'; foRoleAssign = 'FinanceOperations'; foUserCreate = 'FinanceOperations' }
$script:Title = @{ Dataverse = 'Dataverse'; FinanceOperations = 'F&O' }
$script:GuidPattern = '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z'
$script:AddressPattern = '\A[^@\s,;]+@[^@\s,;]+\z'
$script:FoUserIdPattern = '\A[^@\s,;]{1,20}\z'
$script:LabelSuffix = '@OData.Community.Display.V1.FormattedValue'
$script:UserFields = 'systemuserid', 'fullname', 'domainname', 'internalemailaddress', 'azureactivedirectoryobjectid', 'isdisabled', 'accessmode', 'applicationid', '_businessunitid_value'
$script:FoUserFields = 'UserID', 'UserName', 'Alias', 'Email', 'Enabled', 'Company', 'NetworkDomain', 'AccountType'
# https://learn.microsoft.com/power-apps/developer/data-platform/reference/entities/systemuser#BKMK_AccessMode
$script:AccessMode = @{ '0' = 'Read-Write'; '1' = 'Administrative'; '2' = 'Read'; '3' = 'Support User'; '4' = 'Non-interactive'; '5' = 'Delegated Admin' }
# The roles that get a warning, with what they let a person do, in one line. What other roles allow isn't read.
# https://learn.microsoft.com/power-apps/maker/model-driven-apps/privileges-required-customization
$script:AdminRole = @{
    Dataverse         = @{
        'System Administrator' = 'full permission to customize and administer the environment, also its security roles, and it can see all data'
        'System Customizer'    = 'permission to customize the environment, and it can see all rows of the custom tables'
    }
    FinanceOperations = @{
        # https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/sysadmin/stay-compliant-user-license-requirement#enabled-users
        'System administrator'   = 'full access to manage F&O, in all companies. Other roles can''t limit a user who has it'
        'Security administrator' = 'the role for people who maintain users and security roles: with it, a person can give roles, also to themselves'
    }
}
# The standard roles keep their template ID in every environment and language:
# https://learn.microsoft.com/power-apps/developer/data-platform/security-roles
$script:RoleTemplate = @{ '627090ff-40a3-4053-8790-584edc5be201' = 'System Administrator'; '119f245c-3cc8-4b62-b31c-d1a046ced15d' = 'System Customizer' }
$script:Learn = @{
    Associate   = 'https://learn.microsoft.com/power-apps/developer/data-platform/webapi/associate-disassociate-table-rows'
    RetrieveUser = 'https://learn.microsoft.com/power-apps/developer/data-platform/aad-group-team#retrieve-a-user'
    AddUser     = 'https://learn.microsoft.com/power-platform/admin/add-users-to-environment'
    CreateUsers = 'https://learn.microsoft.com/power-platform/admin/create-users#add-users-to-dataverse'
    AssignRole  = 'https://learn.microsoft.com/power-platform/admin/assign-security-roles'
    DeleteUsers = 'https://learn.microsoft.com/power-platform/admin/delete-users'
    FoUser      = 'https://learn.microsoft.com/dynamics365/fin-ops-core/fin-ops/sysadmin/create-new-users'
    FoRole      = 'https://learn.microsoft.com/dynamics365/fin-ops-core/fin-ops/sysadmin/assign-users-security-roles'
    Duties      = 'https://learn.microsoft.com/dynamics365/fin-ops-core/fin-ops/sysadmin/identify-resolve-conflicts-segregation-duties'
}
$script:RoleNotChecked = "Not checked: the plugin didn't read what this role allows. It isn't one of the administrator roles that the plugin knows by name ({0}), but it can be a copy of one, or one of them under another name."
$script:AddByHand = "By hand: Power Platform admin center, Manage, Environments, the environment, Settings, Users + permissions, Users, Add user. $($script:Learn.AddUser)"
$script:Undocumented = 'UNDOCUMENTED: Microsoft has no page for this request ({0}). The plugin sends what the maintainer sent by hand with success in 2026, and reads the result back.'

function Get-AccessChangeDraftFolder {
    <#
    .SYNOPSIS
        The folder for saved drafts. Tests replace it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return Get-D365DataFolder -Name 'access-drafts'
}

#region The draft

function Test-AccessChangeContent {
    <#
    .SYNOPSIS
        Checks the fields of a draft and returns them in a fixed form. Sends nothing.
    .DESCRIPTION
        Used for the file that Claude writes and again for the saved draft before the request. One draft is one
        person and one role: a list is refused.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Draft)
    $operation = [string]$Draft['operation']
    if ($operation -cnotin @($script:InputKeys.Keys)) { throw "'operation' must be one of: $(($script:InputKeys.Keys | Sort-Object) -join ', ')." }
    $system = $script:System[$operation]
    $content = [ordered]@{ operation = $operation }
    $content.environment = Test-ChangeDraftText -Name 'environment' -Value $Draft['environment'] -MaxLength 100 -Required -SingleLine

    $example = $system -eq 'Dataverse' ? 'the sign-in name, such as megan@contoso.com, or the object ID of the account in Microsoft Entra' :
    'the sign-in name, such as megan@contoso.com, or the F&O user ID'
    if ($Draft['person'] -is [array]) { throw "'person' must be one person: $example. One change is for one person." }
    $person = Test-ChangeDraftText -Name 'person' -Value $Draft['person'] -MaxLength 113 -Required -SingleLine
    $isAddress = $person -match $script:AddressPattern
    $isId = $person -match $script:GuidPattern
    if ($operation -cin 'dataverseUserAdd', 'foUserCreate') {
        if (-not $isAddress) { throw "'person' must be the sign-in name of one person, such as megan@contoso.com: the preview reads the account in Microsoft Entra, to show who it is." }
    } elseif ($system -eq 'FinanceOperations') {
        if ($isId) { throw "F&O doesn't find a user by an object ID. 'person' must be the sign-in name or the F&O user ID." }
        if (-not $isAddress -and $person -notmatch $script:FoUserIdPattern) { throw "'person' must be one person: $example. A name can fit two people." }
    } elseif (-not $isAddress -and -not $isId) { throw "'person' must be one person: $example. A name can fit two people." }
    $content.person = $person

    if ($operation -clike '*RoleAssign') {
        if ($Draft['role'] -is [array]) { throw "'role' must be one role. Each role is its own change, with its own preview and its own yes." }
        $role = Test-ChangeDraftText -Name 'role' -Value $Draft['role'] -MaxLength 200 -Required -SingleLine
        if ($role.Contains(';')) { throw "'role' must be one role. Each role is its own change, with its own preview and its own yes." }
        $content.role = $role
    }
    if ($operation -ceq 'foUserCreate') {
        $content.userId = Test-ChangeDraftText -Name 'userId' -Value $Draft['userId'] -MaxLength 20 -Required -SingleLine
        if ($content.userId -notmatch '\A[A-Za-z0-9._-]{1,20}\z') { throw "'userId' must have 1 to 20 letters, digits, points, hyphens or underscores." }
        $content.userName = Test-ChangeDraftText -Name 'userName' -Value $Draft['userName'] -MaxLength 100 -Required -SingleLine
        $content.company = Test-ChangeDraftText -Name 'company' -Value $Draft['company'] -MaxLength 4 -Required -SingleLine
        if ($content.company -notmatch '\A[A-Za-z0-9_-]{1,4}\z') { throw "'company' must be the ID of an F&O company, such as USMF." }
        $content.homeDomain = Test-ChangeDraftText -Name 'homeDomain' -Value $Draft['homeDomain'] -MaxLength 200 -SingleLine
        if ($content.homeDomain -and $content.homeDomain -notmatch '\A[A-Za-z0-9-]{1,63}(\.[A-Za-z0-9-]{1,63}){1,5}\z') {
            throw "'homeDomain' must be the domain of the home organization of a guest, such as fabrikam.com."
        }
    }
    return $content
}

function Read-AccessChangeInput {
    <#
    .SYNOPSIS
        Reads and checks a draft file that Claude wrote. Sends nothing.
    .EXAMPLE
        Read-AccessChangeInput -Path 'C:\Temp\draft.json'
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][string]$Path)
    $draft = Read-ChangeDraftInput -Path $Path -Keys $script:InputKeys
    try {
        return Test-AccessChangeContent -Draft $draft
    } catch {
        throw (New-D365Error -Status 'draft-error' -Message "$($_.Exception.Message) Nothing was sent.")
    }
}

#endregion

#region Reads

function Get-EnvironmentText {
    # The environment in full: its name in the configuration, its type, the product and the address.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    return "$($Session.Environment) ($($Session.Type)), $($script:Title[$Session.System]), $($Session.Host)"
}

function Test-SelfAccount {
    # Is one of these sign-in names the account that is signed in? A guest has the name alex_fabrikam.com#EXT#@...
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Account, [AllowEmptyCollection()][AllowEmptyString()][string[]]$Name)
    $guest = $Account.Replace('@', '_') + '#EXT#@'
    foreach ($item in $Name) {
        if ($item -and ($item -eq $Account -or $item.StartsWith($guest, [StringComparison]::OrdinalIgnoreCase))) { return $true }
    }
    return $false
}

function Get-EnvironmentCheck {
    <#
    .SYNOPSIS
        What the Power Platform says about the environment of a change: its type, and whether the addresses in
        d365-project.json belong to it. Only reads, with the account in access.environmentAdmin.
    .DESCRIPTION
        If the ID and an address of the entry belong to two environments, it stops. If the read isn't possible, the
        change goes on, and Warning says that nothing was checked. An address that the service doesn't show is
        "not checked", never "ok". State has no error text: that could differ between two reads of the same state.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Session)
    $result = [pscustomobject]@{ Text = ''; State = ''; Warning = ''; ReadAs = ''; ServiceType = ''; FullName = '' }
    try { $opened = Open-D365Environment -Config $Config -Environment $Session.Environment }
    catch {
        $status = Get-D365ErrorStatus -ErrorRecord $_
        $message = ConvertTo-OneLine -Text $_.Exception.Message
        # The entry is wrong, for example its ID and an address are of two environments: nothing is changed in either.
        if ($status -eq 'config-error') { throw (New-D365Error -Status $status -Message (($message -replace ' Nothing (is shown|was sent)\.\z', '') + ' Nothing was sent.')) }
        $result.Text = "not checked ($status): $message"
        $result.State = "not checked ($status)"
        $result.Warning = "NOT CHECKED: the type and the addresses of the environment were not read from the Power Platform ($status). " +
        'The type is only what d365-project.json says, and nobody checked that its Dataverse and F&O addresses belong to one environment.'
        return $result
    }
    try { $result.ReadAs = $opened.Session.ReadAs } finally { Remove-D365AdminSession -Session $opened.Session }
    $fact = $opened.Fact
    $result.ServiceType = $fact.Type
    $result.FullName = $fact.FullName
    # Open-D365Environment stops when an address of the entry and of the service differ. It says nothing when the service has none.
    $pairs = @(
        [pscustomobject]@{ Name = 'dataverseUrl'; Title = 'Dataverse'; Wanted = Get-UrlHost -Url $opened.Entry.DataverseUrl; Found = $fact.Dataverse }
        [pscustomobject]@{ Name = 'foUrl'; Title = 'F&O'; Wanted = Get-UrlHost -Url $opened.Entry.FoUrl; Found = $fact.Fno }
    ) | Where-Object Wanted
    $checked = @($pairs | Where-Object Found | ForEach-Object Name)
    $missing = @($pairs | Where-Object { -not $_.Found })
    $notChecked = @($missing | ForEach-Object Name)
    $result.State = "$($fact.Id), type $($fact.Type), checked: $($checked -join ', '), not checked: $($notChecked -join ', ')"
    $result.Text = "In the Power Platform: $($fact.FullName), type $($fact.Type ? $fact.Type : 'unknown'). " + ($missing.Count ?
        "$($checked.Count ? "Checked: $($checked -join ', '). " : '')Not checked: $($notChecked -join ', '), because the service shows no such address for this environment." :
        "The addresses of d365-project.json belong to it: $($checked -join ', ').")
    $result.Warning = @(
        if ($missing.Count) {
            "NOT CHECKED: the Power Platform shows no $(@($missing | ForEach-Object Title) -join ' and no ') address for $($fact.FullName), so nobody checked that " +
            "$(@($missing | ForEach-Object Wanted) -join ' and ') of d365-project.json belong$($missing.Count -eq 1 ? 's' : '') to this environment" +
            ($Session.Host -in @($missing | ForEach-Object Wanted) ? ', or that the type above is the type of the environment of this change.' : '.')
        }
        if (-not $fact.Type) { "NOT CHECKED: the Power Platform gave no type for $($fact.FullName). The type is only what d365-project.json says." }
    ) -join "`n"
    return $result
}

function Get-DirectoryCheck {
    <#
    .SYNOPSIS
        The account in Microsoft Entra of a user who gets a role. Only reads, with the account in access.environmentAdmin.
    .DESCRIPTION
        With an object ID (Dataverse), the account is read by that ID. Without one (F&O), it is found by the exact sign-in
        name. An account that isn't there or is turned off is refused. If Microsoft Entra can't be read, the change goes
        on, and Warning says that nobody checked the account.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Session, [string]$ObjectId, [Parameter(Mandatory)][string]$SignInName,
        [Parameter(Mandatory)][string]$UserText)
    $result = [pscustomobject]@{ Id = ''; Text = ''; State = ''; Warning = ''; ReadAs = '' }
    $entry = @($Config.Environments | Where-Object Name -EQ $Session.Environment)[0]
    try {
        $read = $ObjectId ? (Invoke-D365TenantRead -Config $Config -TenantId $entry.TenantId -Read PersonById -Value $ObjectId) :
        (Invoke-D365TenantRead -Config $Config -TenantId $entry.TenantId -Read PersonByAddress -Value $SignInName)
    } catch {
        $status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Text = "not checked ($status): $(ConvertTo-OneLine -Text $_.Exception.Message)"
        $result.State = "not checked ($status)"
        $result.Warning = "NOT CHECKED: Microsoft Entra was not read ($status), so nobody checked that the account of $UserText still exists and is enabled."
        return $result
    }
    $guest = $SignInName.Replace('@', '_') + '#EXT#@'
    $people = @($read.Items | Where-Object {
            $name = [string](Get-PropertyValue $_ 'userPrincipalName' '')
            # An email alone is not the sign-in name of an account of this tenant. A person of another organization has the email there.
            $ObjectId ? ([string](Get-PropertyValue $_ 'id' '') -eq $ObjectId) : ($name -eq $SignInName -or ($name -like '*#EXT#*' -and
                ([string](Get-PropertyValue $_ 'mail' '') -eq $SignInName -or $name.StartsWith($guest, [StringComparison]::OrdinalIgnoreCase))))
        })
    $what = $ObjectId ? "the object ID $ObjectId" : "the sign-in name $SignInName"
    if (-not $read.Complete -or $people.Count -gt 1) {
        throw (New-D365Error -Status 'several-found' -Message "$($people.Count)$($read.Complete ? '' : ' or more') accounts in Microsoft Entra have $what of $UserText. The plugin gives no role when it isn't sure who the person is. Nothing was sent.")
    }
    if ($people.Count -eq 0) {
        throw (New-D365Error -Status 'refused' -Message (
                "The account of $UserText, with $what, isn't in Microsoft Entra any more: it was deleted$($ObjectId ? '' : ' or got another sign-in name'). The plugin gives no role to such a user. Nothing was sent."))
    }
    $id = [string](Get-PropertyValue $people[0] 'id' '')
    $enabled = Get-PropertyValue $people[0] 'accountEnabled'
    $name = ConvertTo-OneLine -Text ([string](Get-PropertyValue $people[0] 'userPrincipalName' ''))
    if ($id -notmatch $script:GuidPattern -or $enabled -isnot [bool] -or -not $name) {
        throw (New-D365Error -Status 'failed' -Message 'Microsoft Graph returned an unexpected answer for the account. Nothing was sent.')
    }
    $shown = "$(Get-SafeText -Text ([string](Get-PropertyValue $people[0] 'displayName' '')) -MaxLength 100) <$name>"
    if (-not $enabled) {
        throw (New-D365Error -Status 'refused' -Message "The account $shown of $UserText exists in Microsoft Entra, but sign-in is turned off. The plugin gives no role to such a user. Nothing was sent.")
    }
    $result.Id = $id.ToLowerInvariant()
    $result.ReadAs = $read.ReadAs
    $result.State = "$($result.Id) $name, enabled"
    $result.Text = "Microsoft Entra: $shown, $(Get-SafeText -Text ([string](Get-PropertyValue $people[0] 'userType' 'unknown type')) -MaxLength 30), enabled, object ID $($result.Id)" + (
        -not $ObjectId ? '. Found by the sign-in name only: the F&O fields that are read have no object ID' : ($name -ne $SignInName ? ". The user row still has the sign-in name $SignInName" : ''))
    # The name in the draft is then not the present name of the account that gets the role.
    if ($ObjectId -and $name -ne $SignInName) { $result.Warning = "OLD SIGN-IN NAME: the user row has $SignInName, but the account in Microsoft Entra is now $name. The role goes to that account." }
    return $result
}

function Find-DirectoryPerson {
    # Exactly one enabled account in Microsoft Entra with this sign-in name. A person of another organization is also found
    # by the email there. Uses access.environmentAdmin. A new user is never made for an account that wasn't read: the
    # preview must name the person.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Address,
        [string]$ByHand)
    $entry = @($Config.Environments | Where-Object Name -EQ $Session.Environment)[0]
    try { $read = Invoke-D365TenantRead -Config $Config -TenantId $entry.TenantId -Read PersonByAddress -Value $Address }
    catch {
        throw (New-D365Error -Status (Get-D365ErrorStatus -ErrorRecord $_) -Message (
                "The account in Microsoft Entra was not read: $(($_.Exception.Message -replace ' Nothing was sent\.\z', ''))$($ByHand ? " Without it, the plugin doesn't make a new user. $ByHand" : '') Nothing was sent."))
    }
    $guest = $Address.Replace('@', '_') + '#EXT#@'
    $people = @($read.Items | Where-Object {
            $name = [string](Get-PropertyValue $_ 'userPrincipalName' '')
            $name -eq $Address -or [string](Get-PropertyValue $_ 'mail' '') -eq $Address -or $name.StartsWith($guest, [StringComparison]::OrdinalIgnoreCase)
        })
    if (-not $read.Complete -or $people.Count -gt 1) {
        throw (New-D365Error -Status 'several-found' -Message (
                "$($people.Count)$($read.Complete ? '' : ' or more') accounts in Microsoft Entra have the sign-in name or email '$Address'. Use the sign-in name of the right one. Nothing was sent."))
    }
    if ($people.Count -eq 0) {
        throw (New-D365Error -Status 'not-found' -Message (
                "No account in Microsoft Entra has the sign-in name or email '$Address'. The plugin doesn't create accounts or invite guests: an administrator of the tenant does that. Nothing was sent."))
    }
    $id = [string](Get-PropertyValue $people[0] 'id' '')
    $enabled = Get-PropertyValue $people[0] 'accountEnabled'
    if ($id -notmatch $script:GuidPattern -or $enabled -isnot [bool]) {
        throw (New-D365Error -Status 'failed' -Message 'Microsoft Graph returned an unexpected answer for the account. Nothing was sent.')
    }
    $person = [pscustomobject]@{
        Id = $id.ToLowerInvariant(); Name = Get-SafeText -Text ([string](Get-PropertyValue $people[0] 'displayName' '')) -MaxLength 100
        SignInName = ConvertTo-OneLine -Text ([string](Get-PropertyValue $people[0] 'userPrincipalName' ''))
        Type = Get-SafeText -Text ([string](Get-PropertyValue $people[0] 'userType' 'unknown type')) -MaxLength 30; ReadAs = $read.ReadAs
        IsExternal = $false; Text = ''
    }
    # A person of another organization can also have the type Member, so the type alone doesn't tell.
    $person.IsExternal = $person.SignInName -like '*#EXT#*'
    if (-not $person.IsExternal -and $person.SignInName -ne $Address) {
        throw (New-D365Error -Status 'not-found' -Message (
                "'$Address' is only the email of $($person.Name), whose sign-in name is $($person.SignInName). If that is the right person, use the sign-in name. Nothing was sent."))
    }
    $person.Text = "$($person.Name) <$Address>, $($person.Type), object ID $($person.Id)" + ($person.SignInName -eq $Address ? '' : ", sign-in name $($person.SignInName)")
    if (-not $enabled) {
        throw (New-D365Error -Status 'refused' -Message "The account $($person.Name) <$Address> exists in Microsoft Entra, but sign-in is turned off. A user administrator of the tenant decides about it first. Nothing was sent.")
    }
    return $person
}

function Find-DataverseUser {
    # One user by the exact sign-in name or object ID, or nothing. Two are an error: nobody is chosen.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Person)
    $isId = $Person -match $script:GuidPattern
    # A filter, never systemusers(azureactivedirectoryobjectid=...): that request would add the person.
    $where = $isId ? "azureactivedirectoryobjectid eq guid:$Person" : "domainname eq text:$Person"
    $rows = Read-AccessRow -Session $Session -Query @{ Entity = 'systemusers'; Select = $script:UserFields; Where = @($where); Top = 2 }
    if ($rows.Count -gt 1) {
        throw (New-D365Error -Status 'several-found' -Message (
                "'$Person' fits $($rows.Count) users of this environment. Use the object ID of the right account in Microsoft Entra. Nothing was sent."))
    }
    if ($rows.Count -eq 0) { return }
    $row = $rows[0]
    $id = [string]$row['systemuserid']
    $mode = [string]$row['accessmode']
    $unit = [string]$row['_businessunitid_value']
    $objectId = [string]$row['azureactivedirectoryobjectid']
    # A changed answer is an error. It is never read as "enabled" or "a person".
    $hasForm = $id -match $script:GuidPattern -and $unit -match $script:GuidPattern -and $row['isdisabled'] -is [bool] -and $script:AccessMode.ContainsKey($mode) -and
    $row.Contains('applicationid') -and $row.Contains('azureactivedirectoryobjectid') -and (-not $objectId -or $objectId -match $script:GuidPattern) -and
    ($isId ? $objectId : ([string]$row['domainname']).Trim()) -eq $Person
    if (-not $hasForm) { throw (New-D365Error -Status 'failed' -Message 'Dataverse returned an unexpected answer for the user. Nothing was sent.') }
    $signInName = ConvertTo-OneLine -Text ([string]$row['domainname'])
    return [pscustomobject]@{
        Id = $id.ToLowerInvariant(); Name = Get-SafeText -Text ([string]$row['fullname']) -MaxLength 100; SignInName = $signInName
        Email = ConvertTo-OneLine -Text ([string]$row['internalemailaddress']); ObjectId = $objectId.ToLowerInvariant(); Disabled = [bool]$row['isdisabled']
        Mode = $script:AccessMode[$mode]; IsApplication = [bool]$row['applicationid']; UnitId = $unit.ToLowerInvariant()
        UnitName = Get-SafeText -Text ([string](Get-PropertyValue $row "_businessunitid_value$($script:LabelSuffix)" $unit)) -MaxLength 100
        Text = "$(Get-SafeText -Text ([string]$row['fullname']) -MaxLength 100) <$signInName>"; FoundBy = ''
    }
}

function Resolve-DataverseUser {
    # The user that the draft or the list names: by the sign-in name or object ID. If there is none, Microsoft Entra may
    # know the address: a guest has another sign-in name here than the email that people use. Then the user is found by the
    # object ID of that one account. FoundBy tells the preview that it was found this way. Nobody found is an error.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Person)
    $user = Find-DataverseUser -Session $Session -Person $Person
    if ($user) { return $user }
    Assert-UserVisible -Session $Session
    $add = 'To add the person, make a draft with "operation": "dataverseUserAdd" first: that is a change of its own. Nothing was sent.'
    if ($Person -match $script:GuidPattern) {
        throw (New-D365Error -Status 'not-found' -Message "The account with the object ID '$Person' is not a user of this environment. $add")
    }
    try { $account = Find-DirectoryPerson -Config $Config -Session $Session -Address $Person }
    catch {
        $status = Get-D365ErrorStatus -ErrorRecord $_
        # Microsoft Entra answered: no account, two accounts, or an account that can't sign in.
        if ($status -in 'not-found', 'several-found', 'refused') { throw }
        throw (New-D365Error -Status 'not-found' -Message (
                "'$Person' is not the sign-in name of a user of this environment. It can be the email of a guest, who has another sign-in name here. " +
                "$($_.Exception.Message -replace ' Nothing was sent\.\z', '') Use the object ID of the account in Microsoft Entra. Nothing was sent."))
    }
    $user = Find-DataverseUser -Session $Session -Person $account.Id
    if (-not $user) {
        throw (New-D365Error -Status 'not-found' -Message "$($account.Name) <$Person> has an account in Microsoft Entra, but is not a user of this environment. $add")
    }
    $user.FoundBy = $Person
    return $user
}

function Assert-DataverseUser {
    # The plugin changes only an enabled user who is a person with an account in Microsoft Entra.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$User)
    $because = if ($User.Disabled) { 'is disabled in this environment. Microsoft disables a user who lost the license, the security group of the environment or the account: that comes first' }
    elseif ($User.IsApplication) { 'is an application user, not a person. An administrator manages it in the Power Platform admin center, under Application users' }
    elseif ($User.Mode -in 'Support User', 'Delegated Admin') { "has the access mode $($User.Mode): it is an account of Microsoft support or of a partner, which Microsoft manages" }
    elseif (-not $User.ObjectId) { "isn't connected to an account in Microsoft Entra, so nobody can sign in with it" }
    if ($because) { throw (New-D365Error -Status 'refused' -Message "The user $($User.Text) $because. The plugin doesn't change such a user. Nothing was sent.") }
}

function Assert-UserVisible {
    # "Not found" is sure only if this account can see other users too. Some accounts see only themselves.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    $isFo = $Session.System -eq 'FinanceOperations'
    $query = $isFo ? @{ Entity = 'SystemUsers'; Select = @('UserID'); Top = 2; AllCompanies = $true } : @{ Entity = 'systemusers'; Select = @('systemuserid'); Top = 2 }
    if ((Read-AccessRow -Session $Session -Query $query).Count -lt 2) {
        throw (New-D365Error -Status 'access-denied' -Message "This account sees no $($isFo ? 'F&O user' : 'user') of the environment, or only itself, so ""not found"" isn't sure. It may not be allowed to read users. Nothing was sent.")
    }
}

function ConvertTo-RoleItem {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Row, [string]$Team = '')
    $id = [string]$Row['roleid']
    if ($id -notmatch $script:GuidPattern) { throw (New-D365Error -Status 'failed' -Message 'Dataverse returned an unexpected answer for a role. Nothing was sent.') }
    $root = [string](Get-PropertyValue $Row '_parentrootroleid_value' $id)
    # Standard is the English name of a standard administrator role, also when the role has another name here.
    $name = Get-SafeText -Text ([string]$Row['name']) -MaxLength 100
    $standard = [string]$script:RoleTemplate[([string](Get-PropertyValue $Row '_roletemplateid_value' '')).ToLowerInvariant()]
    if (-not $standard -and $script:AdminRole.Dataverse.ContainsKey($name)) { $standard = $name }
    return [pscustomobject]@{
        Id = $id.ToLowerInvariant(); Name = $name; RootId = $root.ToLowerInvariant(); Team = $Team
        Allows = $standard ? [string]$script:AdminRole.Dataverse[$standard] : ''
        Title = $standard -and $standard -ne $name ? "$name ($standard)" : $name
    }
}

function Get-DataverseDirectRole {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$UserId)
    $rows = @(Read-UserRow -Session $Session -Read DirectRoles -Id $UserId)
    foreach ($row in $rows) { ConvertTo-RoleItem -Row $row }
}

function Get-DataverseTeamRole {
    # The roles that a user has through teams. Only shown: they are never copied and never changed.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$UserId)
    $teams = @(Read-UserRow -Session $Session -Read Teams -Id $UserId)
    if ($teams.Count -gt 20) { throw (New-D365Error -Status 'failed' -Message "The user is in $($teams.Count) teams: their roles were not read.") }
    foreach ($team in $teams) {
        $rows = @(Read-UserRow -Session $Session -Read TeamRoles -Id ([string]$team['teamid']))
        foreach ($row in $rows) { ConvertTo-RoleItem -Row $row -Team (Get-SafeText -Text ([string]$team['name']) -MaxLength 100) }
    }
}

function Find-DataverseRole {
    # The role with this name in the business unit of the user. Each business unit has its own copy of a role.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][pscustomobject]$User)
    $rows = Read-AccessRow -Session $Session -Query @{
        Entity = 'roles'; Select = 'roleid', 'name', '_businessunitid_value', '_parentrootroleid_value', '_roletemplateid_value'
        Where = "name eq text:$Name", "_businessunitid_value eq guid:$($User.UnitId)"; Top = 2
    }
    # Only this name in this business unit is the role that was asked for.
    $rows = @($rows | Where-Object { ([string]$_['name']).Trim() -eq $Name -and [string]$_['_businessunitid_value'] -eq $User.UnitId })
    if ($rows.Count -eq 0) {
        throw (New-D365Error -Status 'not-found' -Message (
                "This environment has no security role '$Name' in the business unit $($User.UnitName) of the person, or this account can't see it. Use the exact name of the role. Nothing was sent."))
    }
    if ($rows.Count -gt 1) {
        throw (New-D365Error -Status 'several-found' -Message "$($rows.Count) security roles of the business unit $($User.UnitName) have the name '$Name'. An administrator assigns the right one in the Power Platform admin center. Nothing was sent.")
    }
    # Without this field, nobody knows whether the role is a standard administrator role.
    if (-not $rows[0].Contains('_roletemplateid_value')) { throw (New-D365Error -Status 'failed' -Message 'Dataverse returned an unexpected answer for the role. Nothing was sent.') }
    return ConvertTo-RoleItem -Row $rows[0]
}

function Find-FinanceUser {
    # One F&O user by the exact sign-in name (Alias) or user ID, or nothing. Two are an error.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Person)
    $field = $Person -match $script:AddressPattern ? 'Alias' : 'UserID'
    $rows = Read-AccessRow -Session $Session -Query @{ Entity = 'SystemUsers'; Select = $script:FoUserFields; Where = @("$field eq text:$Person"); Top = 2; AllCompanies = $true }
    if ($rows.Count -gt 1) {
        throw (New-D365Error -Status 'several-found' -Message "'$Person' fits $($rows.Count) F&O users. Use the F&O user ID of the right one. Nothing was sent.")
    }
    if ($rows.Count -eq 0) { return }
    $row = $rows[0]
    $id = [string]$row['UserID']
    $enabled = [string]$row['Enabled']
    $hasForm = $id -match '\A[^\p{Cc}\p{Cf}\p{Zl}\p{Zp}]{1,20}\z' -and $enabled -in 'True', 'False', 'Yes', 'No' -and $row.Contains('AccountType') -and $row.Contains('Alias') -and
    ([string]$row[$field]).Trim() -eq $Person
    if (-not $hasForm) { throw (New-D365Error -Status 'failed' -Message 'F&O returned an unexpected answer for the user. Nothing was sent.') }
    $alias = ConvertTo-OneLine -Text ([string]$row['Alias'])
    return [pscustomobject]@{
        Id = $id; Name = Get-SafeText -Text ([string]$row['UserName']) -MaxLength 100; Alias = $alias; Email = ConvertTo-OneLine -Text ([string]$row['Email'])
        Enabled = $enabled -in 'True', 'Yes'; Company = Get-SafeText -Text ([string]$row['Company']) -MaxLength 10
        AccountType = Get-SafeText -Text ([string]$row['AccountType']) -MaxLength 40
        Text = "$(Get-SafeText -Text ([string]$row['UserName']) -MaxLength 100) <$alias>"
    }
}

function Assert-FinanceUser {
    # F&O has no field that marks a support or service account. This is what the entity shows.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$User)
    $because = if (-not $User.Enabled) { 'is not enabled' }
    elseif (-not $User.Alias) { 'has no sign-in name, so nobody can say whose account it is' }
    elseif ($User.AccountType -ne 'ClaimsUser') { "has the account type '$($User.AccountType)', not ClaimsUser: it is a group or another kind of account, not a person of Microsoft Entra" }
    if ($because) { throw (New-D365Error -Status 'refused' -Message "The F&O user $($User.Id) ($($User.Text)) $because. The plugin doesn't change such a user. Nothing was sent.") }
}

function Get-FinanceUserRole {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$UserId)
    $rows = Read-AccessRow -Session $Session -Query @{
        Entity = 'SecurityUserRoles'; Select = 'UserId', 'SecurityRoleIdentifier', 'SecurityRoleName', 'AssignmentStatus'; Where = @("UserId eq text:$UserId"); Top = 500; AllCompanies = $true
    }
    if ($rows.Count -gt 500) { throw (New-D365Error -Status 'failed' -Message 'The user has more than 500 role assignments: only a part was read. Nothing was sent.') }
    foreach ($row in $rows) {
        $identifier = [string]$row['SecurityRoleIdentifier']
        if (-not $identifier.Trim() -or [string]$row['UserId'] -ne $UserId) { throw (New-D365Error -Status 'failed' -Message 'F&O returned an unexpected answer for the roles of the user. Nothing was sent.') }
        [pscustomobject]@{ Identifier = $identifier; Name = [string]$row['SecurityRoleName']; Status = Get-SafeText -Text ([string]$row['AssignmentStatus']) -MaxLength 30 }
    }
}

function Find-FinanceRole {
    <#
    .SYNOPSIS
        The identifier and the name of one F&O role, read from a user who has it. UNDOCUMENTED entity.
    .DESCRIPTION
        Microsoft documents no list of the F&O roles for this. The request needs the identifier and the name, so a
        role that no user has yet can't be assigned here.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Role)
    foreach ($field in 'SecurityRoleName', 'SecurityRoleIdentifier') {
        $rows = Read-AccessRow -Session $Session -Query @{
            Entity = 'SecurityUserRoles'; Select = 'SecurityRoleIdentifier', 'SecurityRoleName'; Where = @("$field eq text:$Role"); Top = 200; AllCompanies = $true
        }
        $isRole = { ([string]$_['SecurityRoleIdentifier']).Trim() -and ([string]$_['SecurityRoleName']).Trim() -and ([string]$_[$field]).Trim() -eq $Role }
        $found = @($rows | Where-Object $isRole | Group-Object { ([string]$_['SecurityRoleIdentifier']).ToUpperInvariant() } | ForEach-Object { $_.Group[0] })
        if ($rows.Count -gt 200 -and $found.Count -eq 1) {
            # More users have the role than were read. Is there another role with this name?
            $rows = Read-AccessRow -Session $Session -Query @{
                Entity = 'SecurityUserRoles'; Select = 'SecurityRoleIdentifier', 'SecurityRoleName'; Top = 1; AllCompanies = $true
                Where = "$field eq text:$Role", "SecurityRoleIdentifier ne text:$($found[0]['SecurityRoleIdentifier'])"
            }
            $found += @($rows | Where-Object $isRole | Select-Object -First 1)
        }
        if ($found.Count -gt 1) {
            $list = @($found | ForEach-Object { Get-SafeText -Text ([string]$_['SecurityRoleIdentifier']) -MaxLength 60 }) -join ', '
            throw (New-D365Error -Status 'several-found' -Message "$($found.Count) roles have the name '$Role': $list. Use the identifier of the right one as the role. Nothing was sent.")
        }
        if ($found.Count -eq 1) { return [pscustomobject]@{ Identifier = [string]$found[0]['SecurityRoleIdentifier']; Name = [string]$found[0]['SecurityRoleName'] } }
    }
    throw (New-D365Error -Status 'not-found' -Message (
            "No user has a role with the name or identifier '$Role' yet, so its identifier can't be read: Microsoft documents no list of the F&O roles for this. " +
            "An F&O system administrator assigns it: System administration, Users, Users, the person, Assign roles. $($script:Learn.FoRole) Nothing was sent."))
}

#endregion

#region The plan of each operation: what is sent, what the user must see, and the state that must not change

function Get-DataverseRolePlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    $user = Resolve-DataverseUser -Session $Session -Config $Config -Person ([string]$Content['person'])
    Assert-DataverseUser -User $user
    $account = Get-DirectoryCheck -Config $Config -Session $Session -ObjectId $user.ObjectId -SignInName $user.SignInName -UserText $user.Text
    $role = Find-DataverseRole -Session $Session -Name ([string]$Content['role']) -User $user
    $direct = @(Get-DataverseDirectRole -Session $Session -UserId $user.Id)
    $present = @($direct | ForEach-Object Name | Sort-Object)
    # Roles through teams are only shown. If they can't be read, the preview says so.
    try { $present += @(Get-DataverseTeamRole -Session $Session -UserId $user.Id | ForEach-Object { "$($_.Name) (through the team $($_.Team))" } | Sort-Object -Unique) }
    catch { $present += "roles through teams: not read ($(ConvertTo-OneLine -Text $_.Exception.Message))" }
    $hasRole = @($direct | Where-Object Id -EQ $role.Id).Count -gt 0
    $allows = $role.Allows
    $isSelf = $Session.ObjectId -eq $user.ObjectId -or (Test-SelfAccount -Account $Session.Account -Name $user.SignInName, $user.Email)
    return [pscustomobject]@{
        Operation = 'DataverseRoleAssign'; Value = @{ UserId = $user.Id; RoleId = $role.Id }
        Existing = $hasRole ? "$($user.Text) has this role already: '$($role.Name)' of the business unit $($user.UnitName)." : ''
        Self = $isSelf ? $user.SignInName : ''; Admin = $allows ? "$($role.Title): $allows." : ''; NotChecked = $account.Warning; ReadAs = $account.ReadAs
        State = [ordered]@{
            user = "$($user.Id) $($user.SignInName), account $($user.ObjectId), enabled, access mode $($user.Mode), business unit $($user.UnitId)"
            account = $account.State
            role = "$($role.Id) $($role.Name)"; roles = @($direct | ForEach-Object Id | Sort-Object) -join ' '; self = "$isSelf"
            duplicates = $hasRole ? "the role $($role.Name)" : 'none'
        }
        Show = [ordered]@{
            Person = "$($user.Text), user $($user.Id), business unit $($user.UnitName)" + ($user.FoundBy ? ". Found in Microsoft Entra by $($user.FoundBy)" : '')
            PersonCheck = $account.Text
            PresentRoles = $present.Count ? ($present -join '; ') : 'none'
            Change = "Assign the security role '$($role.Name)' of the business unit $($user.UnitName) (role $($role.Id))"
            RoleAllows = $allows ? $allows : "Not checked: the plugin didn't read what this role allows. It isn't System Administrator or System Customizer, but it can be a copy of one, or allow a lot."
            Details = "The role is added to the roles of the person: nothing is removed. What a role allows isn't read. $($script:Learn.AssignRole)"
            Undo = "The plugin can't remove a role. A system administrator does it in the Power Platform admin center: Manage, Environments, the environment, Settings, " +
            "Users + permissions, Users, the person, Manage security roles, clear '$($role.Name)', Save."
            Documented = $script:Learn.Associate
        }
    }
}

function Get-DataverseUserAddPlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    $address = [string]$Content['person']
    $person = Find-DirectoryPerson -Config $Config -Session $Session -Address $address -ByHand $script:AddByHand
    $text = "$($person.Name) <$address>"
    $existing = Find-DataverseUser -Session $Session -Person $person.Id
    if ($existing -and $existing.Disabled) {
        throw (New-D365Error -Status 'refused' -Message (
                "$text has a user in this environment already, but it is disabled. Microsoft enables it again when the person has a license, is in the security group of the environment, and opens the environment. Nothing was sent."))
    }
    if (-not $existing) {
        $other = Find-DataverseUser -Session $Session -Person $person.SignInName
        if ($other) {
            throw (New-D365Error -Status 'refused' -Message (
                    "A user with the sign-in name $($other.SignInName) exists, but it belongs to another account in Microsoft Entra ($($other.ObjectId ? $other.ObjectId : 'none')). " +
                    'The account was probably deleted and created again. An administrator decides which user stays. Nothing was sent.'))
        }
        Assert-UserVisible -Session $Session
    }
    return [pscustomobject]@{
        Operation = 'DataverseUserAdd'; Value = @{ ObjectId = $person.Id }
        Existing = $existing ? ("$text is a user of this environment already, with the sign-in name $($existing.SignInName) (user $($existing.Id), business unit $($existing.UnitName)). " +
            "To give a role, make a draft with ""operation"": ""dataverseRoleAssign"" and that sign-in name, or the object ID $($person.Id).") : ''
        Self = ''; Admin = ''; NotChecked = ''; ReadAs = $person.ReadAs
        State = [ordered]@{ person = "$($person.Id) $($person.SignInName), enabled, $($person.Type)"; duplicates = $existing ? "the user $($existing.Id)" : 'none' }
        Show = [ordered]@{
            Person = $person.Text
            PersonCheck = 'The person is the account that was read in Microsoft Entra, and it is enabled.'
            PresentRoles = $existing ? 'not read: the person is a user of this environment already' : 'not a user of this environment yet'
            Change = 'Add the person as a user of this environment. Microsoft decides whether it adds the person'
            RoleAllows = ''
            Details = 'Microsoft puts the user in the root business unit, gives the roles that come by themselves (by license, or for every user), and adds the person to the teams of ' +
            "their Microsoft Entra groups. The person needs a license and must be in the security group of the environment, if there is one. Microsoft has exceptions, such as administrators of the tenant: $($script:Learn.CreateUsers) " +
            'This preview checked neither the license nor the group: Get-D365UserAccess.ps1 does. Any other role is a change of its own, after this one.'
            Undo = "The plugin can't remove a user, and an administrator can't just delete one either: Microsoft disables a user who loses the license or the security group, and only a disabled user can be deleted, " +
            "normally after the account is deleted in Microsoft Entra. $($script:Learn.DeleteUsers)"
            Documented = $script:Learn.RetrieveUser
        }
    }
}

function Get-FinanceRolePlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    $person = [string]$Content['person']
    $user = Find-FinanceUser -Session $Session -Person $person
    if (-not $user) {
        Assert-UserVisible -Session $Session
        throw (New-D365Error -Status 'not-found' -Message (
                "'$person' has no F&O user in this environment. To create one, make a draft with ""operation"": ""foUserCreate"" first: that is a change of its own. Nothing was sent."))
    }
    Assert-FinanceUser -User $user
    $account = Get-DirectoryCheck -Config $Config -Session $Session -SignInName $user.Alias -UserText "the F&O user $($user.Id) ($($user.Text))"
    $role = Find-FinanceRole -Session $Session -Role ([string]$Content['role'])
    $roleName = Get-SafeText -Text $role.Name -MaxLength 100
    $roleId = Get-SafeText -Text $role.Identifier -MaxLength 100
    $roles = @(Get-FinanceUserRole -Session $Session -UserId $user.Id)
    $same = @($roles | Where-Object Identifier -EQ $role.Identifier)
    $allows = $role.Identifier -eq '-SYSADMIN-' ? $script:AdminRole.FinanceOperations['System administrator'] : [string]$script:AdminRole.FinanceOperations[$role.Name]
    $isSelf = ($account.Id -and $Session.ObjectId -eq $account.Id) -or (Test-SelfAccount -Account $Session.Account -Name $user.Alias, $user.Email)
    $present = @($roles | ForEach-Object { (Get-SafeText -Text $_.Name -MaxLength 100) + ($_.Status -in '', 'Enabled' ? '' : " ($($_.Status))") } | Sort-Object -Unique)
    return [pscustomobject]@{
        Operation = 'FoRoleAssign'; Value = @{ UserId = $user.Id; RoleIdentifier = $role.Identifier; RoleName = $role.Name }
        Existing = $same.Count ? ("$($user.Text) has this role already: '$roleName' ($roleId)" +
            ($same[0].Status -in '', 'Enabled' ? '.' : ", with the status $($same[0].Status). An F&O system administrator changes the status in F&O.")) : ''
        Self = $isSelf ? $user.Alias : ''; Admin = $allows ? "${roleName}: $allows." : ''; NotChecked = $account.Warning; ReadAs = $account.ReadAs
        State = [ordered]@{
            user = "$($user.Id) $($user.Alias), enabled, $($user.AccountType), company $($user.Company)"; account = $account.State; role = "$($role.Identifier) $($role.Name)"
            roles = @($roles | ForEach-Object { "$($_.Identifier) ($($_.Status))" } | Sort-Object) -join '; '; self = "$isSelf"
            duplicates = $same.Count ? "the role $roleName" : 'none'
        }
        Show = [ordered]@{
            Person = "$($user.Text), F&O user $($user.Id), company $($user.Company)"
            PersonCheck = $account.Text
            PresentRoles = $present.Count ? ($present -join '; ') : 'none'
            Change = "Assign the security role '$roleName' ($roleId), for all companies"
            RoleAllows = $allows ? $allows : ($script:RoleNotChecked -f 'System administrator, Security administrator')
            Details = "The role is added to the roles of the user: nothing is removed. It counts in all companies: a limit to some organizations is set in F&O, and the limits of the present roles are not read. " +
            "What a role allows, and which license it needs, isn't read. Rules for segregation of duties are not checked here, and Microsoft doesn't say whether F&O checks them for this request: $($script:Learn.Duties)"
            Undo = "The plugin can't remove a role. An F&O system administrator does it: System administration, Security, Assign users to roles, the role '$roleName', the user, Remove. $($script:Learn.FoRole)"
            Documented = $script:Undocumented -f 'POST data/SecurityUserRoles'
        }
    }
}

function Get-FinanceUserCreatePlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    $address = [string]$Content['person']
    $userId = [string]$Content['userId']
    $person = Find-DirectoryPerson -Config $Config -Session $Session -Address $address -ByHand (
        "By hand: an F&O system administrator adds the user in System administration, Users, Users, with New or Import users. $($script:Learn.FoUser)")
    $isGuest = $person.IsExternal -or $person.Type -eq 'Guest'
    if (-not $isGuest -and $Content['homeDomain']) {
        throw (New-D365Error -Status 'config-error' -Message (
                "$($person.Name) <$address> is an account of this tenant, not a guest: leave out ""homeDomain"". $($script:Learn.FoUser) Nothing was sent."))
    }
    if ($isGuest -and -not $Content['homeDomain']) {
        throw (New-D365Error -Status 'config-error' -Message (
                "$($person.Name) <$address> is a guest in this tenant. F&O needs the provider of the home organization: add ""homeDomain"": ""<domain of the home organization>"" to the draft. $($script:Learn.FoUser) Nothing was sent."))
    }
    $taken = Find-FinanceUser -Session $Session -Person $userId
    $same = Find-FinanceUser -Session $Session -Person $address
    # The F&O user of a guest can also have the sign-in name in this tenant.
    if (-not $same -and $person.SignInName -ne $address) { $same = Find-FinanceUser -Session $Session -Person $person.SignInName }
    if (-not $taken -and -not $same) { Assert-UserVisible -Session $Session }
    $existing = if ($same) { "$address has an F&O user already: $($same.Id) ($($same.Enabled ? 'enabled' : 'not enabled')). To give a role, make a draft with ""operation"": ""foRoleAssign""." }
    elseif ($taken) { "The user ID '$userId' is taken by $($taken.Text). Choose another one." }
    $provider = "https://sts.windows.net/$($Content['homeDomain'])"
    return [pscustomobject]@{
        Operation = 'FoUserCreate'; Value = @{ UserId = $userId; UserName = [string]$Content['userName']; Email = $address; Company = [string]$Content['company']; Provider = $provider }
        Existing = [string]$existing; Self = ''; Admin = ''; NotChecked = ''; ReadAs = $person.ReadAs
        State = [ordered]@{
            account = "$($person.Id) $($person.SignInName), enabled, $($person.Type)"
            duplicates = $same ? "the user $($same.Id)" : ($taken ? "the user ID $userId" : 'none')
        }
        Show = [ordered]@{
            Person = $person.Text
            PersonCheck = 'The person is the account that was read in Microsoft Entra, and it is enabled.'
            PresentRoles = 'no F&O user yet'
            Change = "Create the F&O user '$userId' ($($Content['userName'])), email $address, company $($Content['company']), provider $provider, language en-us, enabled, without a role"
            RoleAllows = ''
            Details = "The user has no role, so the person can't open anything yet: each role is its own change, after this one. The company isn't checked here: F&O refuses one that doesn't exist. " +
            "Not set: the person of the user, and options such as the time zone. In a new environment, this request can take minutes. $($script:Learn.FoUser)"
            Undo = "The plugin can't delete or disable a user. An F&O system administrator does it: System administration, Users, Users."
            Documented = $script:Undocumented -f 'POST data/SystemUsers'
        }
    }
}

function Get-AccessChangePlan {
    # Reads everything that one change needs. Used by the preview and again just before the request. Only reads.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][System.Collections.IDictionary]$Content)
    # First: an entry whose ID and addresses are of two environments stops before anything else is read.
    $check = Get-EnvironmentCheck -Config $Config -Session $Session
    $plan = switch -CaseSensitive ([string]$Content['operation']) {
        'dataverseRoleAssign' { Get-DataverseRolePlan -Session $Session -Config $Config -Content $Content }
        'dataverseUserAdd' { Get-DataverseUserAddPlan -Session $Session -Config $Config -Content $Content }
        'foRoleAssign' { Get-FinanceRolePlan -Session $Session -Config $Config -Content $Content }
        'foUserCreate' { Get-FinanceUserCreatePlan -Session $Session -Config $Config -Content $Content }
        default { throw (New-D365Error -Status 'draft-error' -Message 'The draft has an operation that this plugin does not have. Nothing was sent.') }
    }
    # The type of the environment, in the project and in the service, is a part of what the user said yes to.
    $plan | Add-Member -NotePropertyName Environment -NotePropertyValue $check
    $plan.State.Insert(0, 'environment', (Get-EnvironmentText -Session $Session))
    $plan.State.Insert(1, 'environmentCheck', $check.State)
    # A value that the write refuses must stop here. After the draft is marked as sent, the result would be "unknown".
    Invoke-D365AccessWrite -Session $Session -Operation $plan.Operation -Value $plan.Value -Execute $script:ExecuteWord[[string]$Content['operation']] -CheckOnly
    return $plan
}

function Get-AccessReadBack {
    # Reads the result of a change with a filter, and says whether it is there. Only reads.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Plan)
    $value = $Plan.Value
    switch ($Plan.Operation) {
        'DataverseRoleAssign' {
            $found = @(Get-DataverseDirectRole -Session $Session -UserId $value.UserId | Where-Object Id -EQ $value.RoleId)
            return $found.Count ? 'yes: the user has the role now' : "no: the role isn't in the list of the user's roles"
        }
        'DataverseUserAdd' {
            # Never with the object ID as a key: that request adds the person.
            $user = Find-DataverseUser -Session $Session -Person $value.ObjectId
            if (-not $user) { return "no: the user isn't in the list of users. Microsoft can need some minutes: read again with a new preview" }
            $roles = try { @(Get-DataverseDirectRole -Session $Session -UserId $user.Id | ForEach-Object Name | Sort-Object) -join '; ' } catch { 'not read' }
            return "$($user.Disabled ? 'no: the user is there, but disabled' : 'yes: the user is enabled'), business unit $($user.UnitName), roles: $($roles ? $roles : 'none')"
        }
        'FoRoleAssign' {
            $found = @(Get-FinanceUserRole -Session $Session -UserId $value.UserId | Where-Object Identifier -EQ $value.RoleIdentifier)
            if (-not $found.Count) { return "no: the role isn't in the list of the user's roles" }
            if ($found[0].Status -in '', 'Enabled') { return "yes: the user has the role now, with the status $($found[0].Status ? $found[0].Status : 'unknown')" }
            return "no: the role is there, but with the status $($found[0].Status). An F&O system administrator checks it, also for a conflict with segregation of duties"
        }
        'FoUserCreate' {
            $user = Find-FinanceUser -Session $Session -Person $value.UserId
            if (-not $user) { return "no: the user isn't in the list of users" }
            return $user.Alias -eq $value.Email -and $user.Enabled ? "yes: the user is there and enabled, company $($user.Company)" : "no: the user is there, but with the sign-in name $($user.Alias), $($user.Enabled ? 'enabled' : 'not enabled')"
        }
    }
}

#endregion

#region Preview, send and list

function New-ChangeRow {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][pscustomobject]$Config)
    # Warning is first: production, the own account, what wasn't checked and an administrator role must be the first lines of the preview.
    return [ordered]@{
        Warning = ''; Project = $Config.Name; Environment = ''; EnvironmentCheck = ''; Account = ''; Operation = ''; Status = ''; Person = ''; PersonCheck = ''
        PresentRoles = ''; Change = ''; RoleAllows = ''
        Details = ''; Undo = ''; Documented = ''; Duplicates = ''; SentBefore = ''; Draft = ''; ExecuteWord = ''; Id = ''; Verified = ''; Note = ''
    }
}

function Set-ChangeRowPlan {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Row, [Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Plan)
    $environment = Get-EnvironmentText -Session $Session
    $Row.Environment = $environment
    $check = $Plan.Environment
    $Row.EnvironmentCheck = $check.Text
    $read = @(if ($check.ReadAs) { 'the Power Platform' }; if ($Plan.ReadAs) { 'Microsoft Entra' })
    $Row.Account = $Session.Account + ($read.Count ? "; $($read -join ' and ') $($read.Count -gt 1 ? 'were' : 'was') read as $(@($check.ReadAs, $Plan.ReadAs | Where-Object { $_ } | Select-Object -Unique) -join ', ')" : '')
    foreach ($name in $Plan.Show.Keys) { $Row[$name] = $Plan.Show[$name] }
    $Row.Duplicates = [string]$Plan.State['duplicates']
    $isProduction = $Session.Type -ne 'non-production'
    $Row.Warning = @(
        # The service knows better than a file: this line comes before all others.
        if (-not $isProduction -and $check.ServiceType -eq 'Production') {
            "PRODUCTION: the Power Platform says that $($check.FullName) is a Production environment, but d365-project.json says non-production for $($Session.Environment). Treat it as production, and correct d365-project.json."
        }
        if ($Plan.Self) { "YOUR OWN ACCOUNT: $($Plan.Self) is the account that is signed in here ($($Session.Account)). You would change your own access." }
        if ($isProduction) {
            "PRODUCTION: $environment. d365-project.json says so, or gives no type: an environment without a type counts as production." +
            ($check.ServiceType -eq 'Production' ? ' The Power Platform says Production too.' : ($check.ServiceType ? " The Power Platform says $($check.ServiceType): find out which one is right." : ''))
        }
        if ($check.Warning) { $check.Warning }
        if ($Plan.NotChecked) { $Plan.NotChecked }
        if ($Plan.Admin) { "ADMINISTRATOR ROLE: $($Plan.Admin)" }
    ) -join "`n"
}

function New-AccessChangeDraft {
    <#
    .SYNOPSIS
        The preview: checks a draft against the environment, saves it, and shows the person, the present roles, the
        change, the warnings and how to undo it. Sends no write request.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Content,
        [Parameter(Mandatory)][string]$ProjectFolder,
        [Parameter(Mandatory)][string]$Folder
    )
    $row = New-ChangeRow -Config $Config
    $row.Operation = [string]$Content['operation']
    $system = $script:System[$row.Operation]
    $session = New-D365DataSession -Config $Config -Environment ([string]$Content['environment']) -System $system
    try {
        $plan = Get-AccessChangePlan -Session $session -Config $Config -Content $Content
    } finally {
        Remove-D365DataSession -Session $session
    }
    Set-ChangeRowPlan -Row $row -Session $session -Plan $plan
    if ($plan.Existing) {
        # No draft is saved: there is nothing to change.
        $row.Status = 'duplicate'
        $row.Warning = ''
        $row.Note = "$($plan.Existing) No draft was saved. Nothing was written."
        return [pscustomobject]$row
    }
    $target = [ordered]@{ environment = $session.Environment; system = $system; host = $session.Host; account = $session.Account }
    $hash = Save-ChangeDraft -Kind $script:Kind -Operation $row.Operation -ProjectFolder $ProjectFolder -Target $target -Content $Content `
        -State $plan.State -Folder $Folder -WhatIf:$WhatIfPreference
    if (-not $WhatIfPreference) {
        # The send reads the saved draft with these checks. A draft that it would refuse must fail here, before the user is asked.
        try {
            $null = Test-AccessChangeContent -Draft (Read-ChangeDraft -Hash $hash -Folder $Folder -Kind $script:Kind).Content
        } catch {
            Remove-Item -LiteralPath (Join-Path $Folder "$hash.json") -Force -ErrorAction SilentlyContinue
            throw (New-D365Error -Status 'draft-error' -Message (
                    ($_.Exception.Message -replace ' Nothing was sent\.\z', '') + ' No draft was saved. Nothing was sent.'))
        }
    }
    $row.Status = 'preview'
    $sent = Get-ChangeDraftSentTime -Hash $hash -Folder $Folder
    $row.SentBefore = $sent ? "Yes, on $($sent.ToString('yyyy-MM-dd HH:mm')). Don't send it again unless the user asks." : 'no'
    $row.Draft = $hash
    $row.ExecuteWord = $script:ExecuteWord[$row.Operation]
    $row.Note = 'Nothing was written. ' + ($row.Warning ? 'Start the question with the Warning. ' : '') + 'One yes is for this one change.'
    return [pscustomobject]$row
}

function Complete-AccessChange {
    <#
    .SYNOPSIS
        Sends a saved draft: one role for one user, or one new user. Reads everything again first, and it must be as
        in the preview.
    .DESCRIPTION
        Errors mean that nothing was written. After the request, problems are in the result, never in an error.
    .PARAMETER Execute
        The exact word of the draft's operation: AccessDataverseRoleAssign, AccessDataverseUserAdd, AccessFoRoleAssign
        or AccessFoUserCreate.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config,
        [Parameter(Mandatory)][string]$ProjectFolder,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Hash,
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][ValidateSet('AccessDataverseRoleAssign', 'AccessDataverseUserAdd', 'AccessFoRoleAssign', 'AccessFoUserCreate', IgnoreCase = $false)][string]$Execute
    )
    $null = Get-Command -Name 'Invoke-D365AccessWrite', 'Read-AccessRow', 'Read-UserRow', 'Open-D365Environment', 'Get-SafeText' -CommandType Function -ErrorAction Stop
    $context = @{ Config = $Config; Session = $null; Plan = $null }
    $readState = {
        param($Draft, $Context)
        try {
            $content = Test-AccessChangeContent -Draft $Draft.Content
        } catch {
            throw (New-D365Error -Status 'draft-error' -Message "The saved draft is not valid: $($_.Exception.Message) Nothing was sent.")
        }
        $system = $script:System[[string]$content['operation']]
        if ($Draft.Target['system'] -ne $system) { throw (New-D365Error -Status 'draft-error' -Message 'The saved draft is for another product. Nothing was sent.') }
        # The same sign-in as for a read: the account, the tenant and the network rule are checked again.
        $Context.Session = New-D365DataSession -Config $Context.Config -Environment ([string]$content['environment']) -System $system
        if ($Context.Session.Account -ne $Draft.Target['account']) {
            throw (New-D365Error -Status 'wrong-identity' -Message (
                    "The draft is for $($Draft.Target['account']), but the project now uses $($Context.Session.Account). Nothing was sent."))
        }
        if ($Context.Session.Environment -ne $Draft.Target['environment'] -or $Context.Session.Host -ne $Draft.Target['host']) {
            throw (New-D365Error -Status 'state-changed' -Message (
                    "The draft is for $($Draft.Target['environment']) at $($Draft.Target['host']), but the configuration now has $($Context.Session.Environment) at $($Context.Session.Host). Make a new preview. Nothing was sent."))
        }
        $Context.Plan = Get-AccessChangePlan -Session $Context.Session -Config $Context.Config -Content $content
        return $Context.Plan.State
    }
    $send = {
        param($Draft, $Context)
        Invoke-D365AccessWrite -Session $Context.Session -Operation $Context.Plan.Operation -Value $Context.Plan.Value -Execute $script:ExecuteWord[$Draft.Operation]
    }
    $readBack = {
        param($Draft, $Context, $Result)
        $null = $Draft, $Result
        Get-AccessReadBack -Session $Context.Session -Plan $Context.Plan
    }
    try {
        $result = Complete-ChangeDraft -Hash $Hash -Folder $Folder -Kind $script:Kind -ProjectFolder $ProjectFolder -Execute $Execute `
            -ExecuteWord $script:ExecuteWord -ReadState $readState -Send $send -ReadBack $readBack -Context $context -WhatIf:$WhatIfPreference
        if ($null -eq $result) { return }   # -WhatIf
        $row = New-ChangeRow -Config $Config
        $row.Status = $result.Status
        $row.Operation = $result.Operation
        $row.Draft = $Hash
        $row.Id = $result.Id
        $row.Verified = $result.Verified
        $row.Note = $result.Note
        try {
            Set-ChangeRowPlan -Row $row -Session $context.Session -Plan $context.Plan
            $row.Warning = ''
            if ($result.Status -eq 'unknown') {
                $row.Note += " To check, make a new preview of the same draft file: it sends nothing, and its status is 'duplicate' if the change is there."
            }
            if ($result.Status -eq 'rejected' -and $result.Operation -eq 'dataverseUserAdd') {
                $row.Note += " The person needs a license and must be in the security group of the environment, if there is one. Check it with Get-D365UserAccess.ps1. $($script:AddByHand)"
            }
        } catch {
            Write-Verbose "A detail of the result was not shown: $($_.Exception.Message)"
        }
        return [pscustomobject]$row
    } finally {
        if ($context.Session) {
            try { Remove-D365DataSession -Session $context.Session } catch { Write-Verbose "The session was not closed: $($_.Exception.Message)" }
        }
    }
}

function Get-AccessRoleList {
    <#
    .SYNOPSIS
        "The same roles as Alex": the roles of one person, and which of them another person has. A list only.
    .DESCRIPTION
        It saves no draft and sends no write. Each role that the person doesn't have is a change of its own: DraftFile
        has the text of its draft file, with one role. Roles through teams are shown, and never copied.
        Status is ok, incomplete (a part wasn't read) or the reason why nothing is shown.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment,
        [Parameter(Mandatory)][ValidateSet('Dataverse', 'FinanceOperations')][string]$System,
        [Parameter(Mandatory)][string]$Person, [Parameter(Mandatory)][string]$LikePerson
    )
    $result = [ordered]@{
        Environment = $Environment; Person = $Person; LikePerson = $LikePerson; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''; Roles = @()
    }
    $session = $null
    try {
        $operation = $System -eq 'Dataverse' ? 'dataverseRoleAssign' : 'foRoleAssign'
        foreach ($text in $Person, $LikePerson) {
            try { $null = Test-AccessChangeContent -Draft @{ operation = $operation; environment = $Environment; person = $text; role = 'x' } }
            catch { throw (New-D365Error -Status 'config-error' -Message "$($_.Exception.Message) Nothing was sent.") }
        }
        $session = New-D365DataSession -Config $Config -Environment $Environment -System $System
        $result.Environment = Get-EnvironmentText -Session $session
        $result.ReadAs = "$($session.AccountAlias) ($($session.Account))"
        $isFo = $System -eq 'FinanceOperations'
        $find = { param([string]$Text) $isFo ? (Find-FinanceUser -Session $session -Person $Text) : (Resolve-DataverseUser -Session $session -Config $Config -Person $Text) }
        $user = & $find $Person
        $other = & $find $LikePerson
        foreach ($pair in @(@($user, $Person), @($other, $LikePerson))) {
            if (-not $pair[0]) {
                Assert-UserVisible -Session $session
                throw (New-D365Error -Status 'not-found' -Message "'$($pair[1])' is not a user of this environment. Nothing was sent.")
            }
        }
        if ($user.Id -eq $other.Id) { throw (New-D365Error -Status 'config-error' -Message 'Both are the same user. Nothing was sent.') }
        if ($isFo) { Assert-FinanceUser -User $user } else { Assert-DataverseUser -User $user }
        $result.Person = $isFo ? "$($user.Text), F&O user $($user.Id)" : "$($user.Text), business unit $($user.UnitName)"
        $result.LikePerson = $isFo ? "$($other.Text), F&O user $($other.Id)" : "$($other.Text), business unit $($other.UnitName)"
        $new = {
            param([string]$Role, [string]$Source, [string]$Has, [string]$Allows, [string]$Next)
            [pscustomobject]@{ Kind = 'Role'; Role = $Role; Source = $Source; PersonHasIt = $Has; Warning = $Allows ? "ADMINISTRATOR ROLE: ${Role}: $Allows." : ''; DraftFile = $Next }
        }
        $draft = { param([string]$Role) [ordered]@{ operation = $operation; environment = $session.Environment; person = $Person; role = $Role } | ConvertTo-Json -Compress }
        if ($isFo) {
            $mine = @(Get-FinanceUserRole -Session $session -UserId $user.Id | ForEach-Object Identifier)
            $result.Roles = @(foreach ($role in Get-FinanceUserRole -Session $session -UserId $other.Id | Sort-Object Name) {
                    $name = Get-SafeText -Text $role.Name -MaxLength 100
                    $has = $role.Identifier -in $mine
                    $allows = $role.Identifier -eq '-SYSADMIN-' ? $script:AdminRole.FinanceOperations['System administrator'] : [string]$script:AdminRole.FinanceOperations[$role.Name]
                    & $new $name ($role.Status -in '', 'Enabled' ? 'direct' : "direct, status $($role.Status)") ($has ? 'yes' : 'no') $allows ($has ? '' : (& $draft $role.Name))
                })
        } else {
            $mine = @(Get-DataverseDirectRole -Session $session -UserId $user.Id | ForEach-Object RootId)
            $result.Roles = @(foreach ($role in Get-DataverseDirectRole -Session $session -UserId $other.Id | Sort-Object Name) {
                    # The person gets the copy of the role in their own business unit: the preview finds it by the name.
                    $has = $role.RootId -in $mine
                    & $new $role.Name 'direct' ($has ? 'yes' : 'no') $role.Allows ($has ? '' : (& $draft $role.Name))
                })
            try {
                $result.Roles += @(foreach ($role in Get-DataverseTeamRole -Session $session -UserId $other.Id | Sort-Object Name, Team) {
                        & $new $role.Name "through the team $($role.Team)" 'not compared' $role.Allows (
                            "No draft: the plugin doesn't change teams or groups. An administrator adds the person to the team, or to its Microsoft Entra group.")
                    })
            } catch {
                $result.Status = 'incomplete'
                $result.Note = "The roles through teams of $($other.Text) were not read: $(ConvertTo-OneLine -Text $_.Exception.Message) "
            }
        }
        if ($isFo) { $result.Note += "A role of $($other.Text) can be limited to some organizations: that is not read, and a role that is assigned here counts in all companies. " }
        $result.Note += 'What a role allows was not checked: a Warning comes only for the administrator roles that the plugin knows. ' +
        'Each role is its own change, with its own preview and its own yes: write the text in DraftFile to a file, and make a preview of it. ' +
        "$($other.Text) may have more than the person needs: the owner of the environment decides. Nothing was written, and no draft was saved."
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        $result.Roles = @()
    } finally {
        if ($session) { Remove-D365DataSession -Session $session }
    }
    return [pscustomobject]$result
}

#endregion

Export-ModuleMember -Function 'Complete-AccessChange', 'Get-AccessChangeDraftFolder', 'Get-AccessRoleList', 'New-AccessChangeDraft', 'Read-AccessChangeInput', 'Test-AccessChangeContent'
