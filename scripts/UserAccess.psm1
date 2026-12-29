#Requires -Version 7.4
<#
    UserAccess - finds the first thing that is missing when one person can't open an environment. Read-only.

    Each thing that a person needs is a layer: account, invitation, sign-in, license, group of the environment, user,
    roles, app. A layer is ok, missing, blocked, "no data" (it was read, but says nothing) or "not read" (with the reason).
    A layer that wasn't read is never shown as missing or as ok, and no result says that a person has access.

    All requests go through D365Skills.psm1. Microsoft Graph, the list of environments and the Business Central admin
    center use the account in access.environmentAdmin. Dataverse, F&O and Business Central users use access.data, and
    Azure DevOps uses access.azureDevOps. Import D365Skills.psm1 first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:LabelSuffix = '@OData.Community.Display.V1.FormattedValue'
$script:SystemProperty = [ordered]@{ Dataverse = 'DataverseUrl'; FinanceOperations = 'FoUrl'; BusinessCentral = 'BcEnvironment' }
$script:SystemTitle = @{
    Dataverse = 'Dataverse'; FinanceOperations = 'F&O'; BusinessCentral = 'Business Central'; AzureDevOps = 'Azure DevOps'
}
# The order in which a person needs them. The first one that is missing or blocked is the answer.
$script:LayerOrder = @(
    'Account', 'Invitation', 'Sign-in', 'License', 'Environment group', 'Guest setting', 'User', 'Roles', 'App', 'Project', 'Person link'
)
$script:Learn = @{
    Account         = 'https://learn.microsoft.com/entra/fundamentals/how-to-create-delete-users'
    Invitation      = 'https://learn.microsoft.com/entra/external-id/reset-redemption-status'
    SignIn          = 'https://learn.microsoft.com/entra/identity-platform/reference-error-codes'
    Policy          = 'https://learn.microsoft.com/entra/identity/conditional-access/troubleshoot-conditional-access'
    License         = 'https://learn.microsoft.com/microsoft-365/admin/manage/assign-licenses-to-users'
    ServicePlans    = 'https://learn.microsoft.com/entra/identity/users/licensing-service-plan-reference'
    Group           = 'https://learn.microsoft.com/power-platform/admin/control-user-access'
    Guest           = 'https://learn.microsoft.com/power-platform/admin/security/guest-access'
    AddUser         = 'https://learn.microsoft.com/power-platform/admin/add-users-to-environment'
    EnableUser      = 'https://learn.microsoft.com/power-platform/admin/create-users#enable-or-disable-user-accounts'
    AdminMode       = 'https://learn.microsoft.com/power-platform/admin/global-service-administrators-can-administer-without-license'
    AssignRole      = 'https://learn.microsoft.com/power-platform/admin/assign-security-roles'
    ShareApp        = 'https://learn.microsoft.com/power-apps/maker/model-driven-apps/share-model-driven-app'
    AppPrivileges   = 'https://learn.microsoft.com/power-apps/maker/model-driven-apps/app-visibility-privileges'
    ShareCanvas     = 'https://learn.microsoft.com/power-apps/maker/canvas-apps/share-app'
    FoUser          = 'https://learn.microsoft.com/dynamics365/fin-ops-core/fin-ops/sysadmin/create-new-users'
    FoRole          = 'https://learn.microsoft.com/dynamics365/fin-ops-core/fin-ops/sysadmin/assign-users-security-roles'
    BcUser          = 'https://learn.microsoft.com/dynamics365/business-central/ui-how-users-permissions'
    BcPermission    = 'https://learn.microsoft.com/dynamics365/business-central/ui-define-granular-permissions'
    BcGroup         = 'https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/tenant-admin-center-manage-access'
    AdoUser         = 'https://learn.microsoft.com/azure/devops/organizations/accounts/add-organization-users'
    AdoSubscription = 'https://learn.microsoft.com/azure/devops/organizations/accounts/faq-user-and-permissions-management'
}

#region Layers and the conclusion

function New-AccessLayer {
    <#
    .SYNOPSIS
        One layer. Value is what can be compared with another person. Needed is $false for a layer that is only a fact.
        Partial means that the values are only a part.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Layer,
        [string]$System = '',   # empty: the same for every product
        [Parameter(Mandatory)][ValidateSet('ok', 'missing', 'blocked', 'no data', 'not read')][string]$Status,
        [string]$Detail = '', [string]$Action = '', [string]$Link = '', [string]$ReadAs = '',
        [string[]]$Value = @(), [bool]$Needed = $true, [bool]$Partial = $false, [string]$Reason = ''
    )
    return [pscustomobject]@{
        Layer = $Layer; System = $System; Status = $Status; Detail = ConvertTo-OneLine -Text $Detail
        Action = $Action; Link = $Link; ReadAs = $ReadAs; Value = $Value; Needed = $Needed; Partial = $Partial; Reason = $Reason
    }
}

function New-UnreadLayer {
    # A layer that couldn't be read. Reason is the status, such as access-denied.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Layer, [string]$System = '', [Parameter(Mandatory)][string]$Because,
        [string]$Reason = 'failed', [string]$ReadAs = '', [bool]$Needed = $true
    )
    return New-AccessLayer -Layer $Layer -System $System -Status 'not read' -Detail "${Reason}: $Because" -ReadAs $ReadAs -Needed $Needed -Reason $Reason
}

function New-UnreadRoleLayer {
    # The roles of a person whose user is missing, or wasn't read. These are two different facts.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$System, [AllowNull()][object[]]$UserLayer, [string]$ReadAs = '', [Parameter(Mandatory)][string]$Because)
    $unread = @($UserLayer | Where-Object { $_.Layer -eq 'User' -and $_.Status -eq 'not read' }) | Select-Object -First 1
    if ($unread) { return New-UnreadLayer -Layer 'Roles' -System $System -Reason $unread.Reason -ReadAs $ReadAs -Because 'The user was not read, so the roles were not read either.' }
    return New-UnreadLayer -Layer 'Roles' -System $System -Reason 'not-found' -ReadAs $ReadAs -Because $Because
}

function Invoke-LayerRead {
    # Runs one read that returns layers. An error becomes a layer that wasn't read, never a missing one.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LayerName, [string]$SystemName = '', [string]$Reader = '',
        [Parameter(Mandatory)][scriptblock]$Script
    )
    try { $found = @(& $Script) }
    catch {
        return New-UnreadLayer -Layer $LayerName -System $SystemName -Because $_.Exception.Message -Reason (Get-D365ErrorStatus -ErrorRecord $_) -ReadAs $Reader
    }
    foreach ($item in $found) { if (-not $item.ReadAs) { $item.ReadAs = $Reader } }
    return $found
}

function Get-AccessConclusion {
    <#
    .SYNOPSIS
        The answer for one product: the first layer that is missing or blocked, and what wasn't read. Sends nothing.
    .DESCRIPTION
        Conclusion is "missing layer", "not proven" (nothing is missing in what was read, but a part wasn't read or says
        nothing) or "nothing missing found". None of them says that the person has access.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Layer, [Parameter(Mandatory)][string]$System)
    $own = @($Layer | Where-Object { $_.Needed -and $_.System -in '', $System } | Sort-Object { $script:LayerOrder.IndexOf($_.Layer) })
    $problems = @($own | Where-Object Status -In 'missing', 'blocked')
    $unknown = @($own | Where-Object Status -In 'not read', 'no data')
    $names = { param($List) @($List | ForEach-Object { "$($_.Layer) ($($_.Status))" }) -join ', ' }
    $title = $script:SystemTitle[$System]
    $result = [ordered]@{ System = $System; Conclusion = ''; FirstMissing = ''; Answer = ''; Action = ''; Link = ''; NotKnown = & $names $unknown }
    if (@($own | Where-Object Status -NE 'not read').Count -eq 0) {
        $result.Conclusion = 'not proven'
        $result.Answer = "Nothing was read for $title, so this says nothing about the access of the person."
    } elseif ($problems.Count -gt 0) {
        $first = $problems[0]
        $position = $script:LayerOrder.IndexOf($first.Layer)
        $before = @($unknown | Where-Object { $script:LayerOrder.IndexOf($_.Layer) -lt $position })
        $result.Conclusion = 'missing layer'
        $result.FirstMissing = $first.Layer
        $result.Action = $first.Action
        $result.Link = $first.Link
        $result.Answer = "First layer that is missing for ${title}: $($first.Layer) ($($first.Status)). $($first.Detail)" +
        ($before.Count -gt 0 ? " Not known before it: $(& $names $before)." : '') +
        ($problems.Count -gt 1 ? " Also missing or blocked: $(& $names ($problems | Select-Object -Skip 1))." : '')
    } elseif ($unknown.Count -gt 0) {
        $result.Conclusion = 'not proven'
        $result.Answer = "Nothing is missing for $title in the layers that were read. Not known: $(& $names $unknown). So this doesn't show that the person can open it."
        # For example a wrong password in the newest sign-in: no missing layer, but the best hint there is.
        $hint = $unknown | Where-Object Action | Select-Object -First 1
        if ($hint) {
            $result.Action = $hint.Action
            $result.Link = $hint.Link
            $result.Answer += " A hint: $($hint.Detail)"
        }
    } else {
        $result.Conclusion = 'nothing missing found'
        $result.Answer = "No missing layer was found for $title in the layers that this check reads. This is no proof that the person can open it: the check doesn't try it, and it doesn't read what the roles allow."
    }
    return [pscustomobject]$result
}

#endregion

#region Answers of the services

function Get-ListAnswer {
    # The rows of an answer with a list, as hashtables. Another form of answer is an error, never an empty list.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([AllowNull()][object]$Answer, [Parameter(Mandatory)][string]$What, [string]$Key = 'value')
    $list = $Answer -is [System.Collections.IDictionary] ? $Answer[$Key] : $null
    if ($list -isnot [array] -or @($list | Where-Object { $_ -isnot [System.Collections.IDictionary] }).Count -gt 0) {
        throw (New-D365Error -Status 'failed' -Message "The service returned an unexpected answer for $What.")
    }
    $hasMore = [bool](Get-PropertyValue $Answer '@odata.nextLink') -or [bool](Get-PropertyValue $Answer 'continuationToken')
    return [pscustomobject]@{ Rows = $list; HasMore = $hasMore }
}

function Read-AccessRow {
    # Rows of one table or entity, with the reader that data-read uses. Always one array: assign it, don't pipe it.
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][hashtable]$Query)
    $answer = Get-ListAnswer -Answer (ConvertFrom-JsonText -Json (Invoke-D365DataRead -Session $Session @Query)) -What $Query.Entity
    return , @($answer.Rows)
}

function Read-UserRow {
    # Rows from the fixed list of reads about one user or app. A list that isn't complete is an error.
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$Read, [Parameter(Mandatory)][string]$Id, [string]$Company)
    $answer = Get-ListAnswer -Answer (Invoke-D365UserRead -Session $Session -Read $Read -Id $Id -Company $Company) -What $Read
    if ($answer.HasMore) { throw (New-D365Error -Status 'failed' -Message "The list $Read has more pages than were read.") }
    return $answer.Rows
}

function Get-FieldText {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Row, [Parameter(Mandatory)][string]$Name, [int]$MaxLength = 100)
    return Get-SafeText -Text ([string](Get-PropertyValue $Row $Name '')) -MaxLength $MaxLength
}

function Format-ValueList {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyCollection()][string[]]$Value, [int]$Limit = 20)
    if ($Value.Count -le $Limit) { return $Value -join '; ' }
    return (@($Value | Select-Object -First $Limit) -join '; ') + "; and $($Value.Count - $Limit) more"
}

function Get-ReaderText {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][pscustomobject]$Session)
    return "$($Session.AccountAlias) ($($Session.Account))"
}

#endregion

#region The person in Microsoft Entra

function New-AccessPerson {
    # Address has every address that a product can know the person by.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([pscustomobject])]
    param([AllowNull()][object]$Node, [string]$Text = '')
    $signInName = [string](Get-PropertyValue $Node 'userPrincipalName' $Text)
    $homeAddress = $signInName -match '\A(?<name>.+)_(?<domain>[^_#@]+)#EXT#@' ? "$($Matches.name)@$($Matches.domain)" : ''
    $mail = [string](Get-PropertyValue $Node 'mail' '')
    $all = @(@($signInName, $mail, $homeAddress) | Where-Object { $_ -match '\A[^@\s]+@[^@\s]+\z' } | Sort-Object -Unique)
    return [pscustomobject]@{
        Id = [string](Get-PropertyValue $Node 'id' ''); Name = Get-FieldText $Node 'displayName'
        SignInName = ConvertTo-OneLine -Text $signInName
        # A product knows a guest by the home address, so that one comes first.
        Address = @(@($mail, $homeAddress, $signInName) | Where-Object { $_ -in $all } | Select-Object -Unique)
        Enabled = Get-PropertyValue $Node 'accountEnabled'; Type = Get-FieldText $Node 'userType'
        Invitation = Get-FieldText $Node 'externalUserState'; UsageLocation = Get-FieldText $Node 'usageLocation'
    }
}

function Find-AccessPerson {
    <#
    .SYNOPSIS
        Finds one person by email, sign-in name or name. Several matches are returned, and nobody is chosen.
    .DESCRIPTION
        Status is ok, not-found, several-found or the status of a failed read. If the directory can't be read, an
        address can still be used for the products: then Person has no ID and the account wasn't read.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [string]$TenantId, [Parameter(Mandatory)][string]$Text)
    $wanted = $Text.Trim()
    $isAddress = $wanted -match '\A[^@\s]+@[^@\s]+\z'
    $result = [pscustomobject]@{ Status = 'ok'; Note = ''; ReadAs = ''; Person = $null; People = @() }
    try {
        $read = Invoke-D365TenantRead -Config $Config -TenantId $TenantId -Read ($isAddress ? 'PersonByAddress' : 'PersonByName') -Value $wanted
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
        if ($isAddress) { $result.Person = New-AccessPerson -Text $wanted }
        return $result
    }
    $result.ReadAs = $read.ReadAs
    $people = @($read.Items | ForEach-Object { New-AccessPerson -Node $_ } | Where-Object Id)
    # "Alex Wil" finds Alex Wilber, but the full name or address of one person is that person.
    $exact = @($people | Where-Object { $isAddress ? ($_.Address -contains $wanted) : ($_.Name -eq $wanted) })
    if ($exact.Count -gt 0 -and $read.Complete) { $people = $exact }
    if ($people.Count -eq 1 -and $read.Complete) { $result.Person = $people[0]; return $result }
    if ($people.Count -eq 0) {
        $result.Status = 'not-found'
        $result.Note = "Nobody in the directory of this tenant has $($isAddress ? 'this address' : 'a name that starts with this')."
        if ($isAddress) { $result.Person = New-AccessPerson -Text $wanted }
        return $result
    }
    $result.Status = 'several-found'
    $result.People = $people
    $result.Note = "Several people match$($read.Complete ? '' : ', and there are more'). Choose one by the sign-in name. Nothing else was read. One person can have two accounts here: an own one and a guest."
    return $result
}

function Get-AccountLayer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Found)
    $person = $Found.Person
    if (-not $person.Id) {
        if ($Found.Status -ne 'not-found') {
            return New-UnreadLayer -Layer 'Account' -Because $Found.Note -Reason $Found.Status
        }
        return New-AccessLayer -Layer 'Account' -Status 'missing' -ReadAs $Found.ReadAs -Link $script:Learn.Account -Detail $Found.Note `
            -Action 'An administrator of the tenant creates the account, or invites the person as a guest.'
    }
    $kind = $person.Type -eq 'Guest' ? 'guest' : 'member'
    if ($person.Enabled -isnot [bool]) {
        New-AccessLayer -Layer 'Account' -Status 'no data' -ReadAs $Found.ReadAs -Detail "The account exists ($kind), but the answer doesn't say whether it is enabled."
    } elseif ($person.Enabled) {
        New-AccessLayer -Layer 'Account' -Status 'ok' -ReadAs $Found.ReadAs -Detail "The account exists and is enabled ($kind)." -Value @("Account: $kind")
    } else {
        New-AccessLayer -Layer 'Account' -Status 'blocked' -ReadAs $Found.ReadAs -Link $script:Learn.Account -Detail "The account exists ($kind), but sign-in is turned off." `
            -Action 'A user administrator of the tenant finds out why the account is off, and turns it on (Account enabled).'
    }
    if ($person.Type -ne 'Guest') { return }
    switch ($person.Invitation) {
        'Accepted' { New-AccessLayer -Layer 'Invitation' -Status 'ok' -ReadAs $Found.ReadAs -Detail 'The guest accepted the invitation.' }
        'PendingAcceptance' {
            New-AccessLayer -Layer 'Invitation' -Status 'blocked' -ReadAs $Found.ReadAs -Link $script:Learn.Invitation -Detail 'The guest has not accepted the invitation yet.' `
                -Action 'The guest accepts the invitation from the email. An administrator can send it again.'
        }
        default { New-AccessLayer -Layer 'Invitation' -Status 'no data' -ReadAs $Found.ReadAs -Detail "The directory doesn't say whether the guest accepted an invitation." }
    }
}

# Directory roles that change what a person needs. https://learn.microsoft.com/entra/identity/role-based-access-control/permissions-reference
$script:AdminRole = @{
    '62e90394-69f5-4237-9190-012177145e10' = 'Global Administrator'
    '11648597-926c-4cf3-9c36-bcebb0ba8dcc' = 'Power Platform Administrator'
    '44367163-eba1-44c3-98af-f5787879f96a' = 'Dynamics 365 Administrator'
    '963797fb-eb3b-4cde-8ce3-5878b3f32a3f' = 'Dynamics 365 Business Central Administrator'
}
# A Power Platform Administrator is no administrator of Business Central:
# https://learn.microsoft.com/dynamics365/business-central/dev-itpro/administration/tenant-admin-center#supported-microsoft-entra-roles-for-access
$script:BcAdminRole = 'Global Administrator', 'Dynamics 365 Administrator', 'Dynamics 365 Business Central Administrator'

function Get-AccessMembership {
    # The IDs and names of the person's groups, and the administrator roles. Only the group of the environment is shown.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [string]$TenantId, [Parameter(Mandatory)][pscustomobject]$Person)
    $result = [pscustomobject]@{ Error = ''; Reason = ''; ReadAs = ''; Complete = $false; Groups = @(); Names = @{}; AdminRoles = @() }
    if (-not $Person.Id) {
        $result.Error = 'The account is not known, so its groups were not read.'
        $result.Reason = 'not-found'
        return $result
    }
    try {
        $read = Invoke-D365TenantRead -Config $Config -TenantId $TenantId -Read PersonMemberships -Value $Person.Id
        $result.ReadAs = $read.ReadAs
        $result.Complete = $read.Complete
        $result.Groups = @($read.Items | ForEach-Object { [string](Get-PropertyValue $_ 'id' '') } | Where-Object { $_ })
        foreach ($item in $read.Items) { $result.Names[[string](Get-PropertyValue $item 'id' '')] = Get-FieldText $item 'displayName' }
        $result.AdminRoles = @($read.Items | ForEach-Object { $script:AdminRole[[string](Get-PropertyValue $_ 'roleTemplateId' '')] } | Where-Object { $_ } | Sort-Object -Unique)
    } catch {
        $result.Error = $_.Exception.Message
        $result.Reason = Get-D365ErrorStatus -ErrorRecord $_
    }
    return $result
}

#endregion

#region Sign-ins

# The products in the sign-in log. https://learn.microsoft.com/power-platform/admin/apps-to-allow ("Project Madeira" is
# Business Central). Azure DevOps has the ID that this plugin uses for its token.
$script:SignInProduct = @{
    '00000007-0000-0000-c000-000000000000' = 'Dataverse'; '4e291c71-d680-4d0e-9640-0a3358e31177' = 'Dataverse'
    '3e62f81e-590b-425b-9531-cad6683656cf' = 'Dataverse'; 'a8f7a65c-f5ba-4859-b2d6-df772c264e9d' = 'Dataverse'
    '00000015-0000-0000-c000-000000000000' = 'FinanceOperations'; '996def3d-b36c-4153-8607-a6fd3c01b89f' = 'BusinessCentral'
    '499b84ac-1321-427f-aa17-267ca6975798' = 'AzureDevOps'
}
# https://learn.microsoft.com/entra/identity-platform/reference-error-codes. Meaning, then who does what.
# Only the codes in $script:SignInBlock need an administrator, so only they can be the first missing layer. A wrong
# password or an unfinished second step is a fact: otherwise one typing mistake would hide a missing license.
$script:SignInBlock = 16003, 50020, 50053, 50057, 50105, 50131, 53000, 53001, 53002, 53003, 65001, 90072, 500213, 530032
$script:PolicyAction = 'An administrator who can read Conditional Access opens this sign-in in the Entra admin center, and decides whether the policy fits this person, device and country.'
$script:SignInCode = @{
    16003  = @('the account was not added to this tenant', 'An administrator of the tenant invites the person as a guest.')
    50020  = @('the account does not exist in this tenant: often the wrong account was used', 'The person signs in with the right account, or an administrator invites this one as a guest.')
    50053  = @('the account is locked after too many tries, or the address of the network is blocked', 'A user administrator unlocks the account, or the person tries from another network.')
    50055  = @('the password expired', 'The person changes the password, or an administrator resets it.')
    50057  = @('the account is disabled', 'A user administrator turns the account on.')
    50072  = @('the person must first set up multifactor authentication', 'The person signs in in a browser and finishes the setup.')
    50074  = @('the multifactor authentication was not finished', 'The person signs in again and confirms the second step. If the phone is new, an administrator resets the method.')
    50076  = @('multifactor authentication is required, for example from a new place', 'The person signs in again and confirms the second step.')
    50079  = @('the person must first set up multifactor authentication', 'The person signs in in a browser and finishes the setup.')
    50097  = @('the device must sign in too', 'The person uses a device that the organization manages.')
    50105  = @('the person is not assigned to this application', 'An administrator assigns the person to the enterprise application in Microsoft Entra.')
    50126  = @('wrong user name or password', 'The person tries again, or resets the password.')
    50131  = @('Conditional Access refused it: device, risk or policy', $script:PolicyAction)
    50144  = @('the password in the local Active Directory expired', 'The person changes the password, or an administrator resets it.')
    50158  = @('another step outside of Microsoft was required, such as terms of use', 'The person signs in again and finishes that step.')
    50173  = @('the old sign-in was ended, for example after a new password', 'The person signs in again.')
    53000  = @('Conditional Access needs a compliant device', $script:PolicyAction)
    53001  = @('Conditional Access needs a device that is joined to the domain', $script:PolicyAction)
    53002  = @('Conditional Access needs an approved app', $script:PolicyAction)
    53003  = @('blocked by Conditional Access: many customers allow only some countries or managed devices', $script:PolicyAction)
    65001  = @('nobody agreed yet that this application may be used', 'An administrator gives consent to the application.')
    90072  = @('the external account does not exist in this tenant', 'An administrator of the tenant invites the person as a guest.')
    500213 = @('the settings of this tenant for other organizations do not allow it', 'An administrator checks the cross-tenant access settings in Microsoft Entra.')
    530032 = @('blocked by a security policy of the tenant', $script:PolicyAction)
}
$script:SignInExpected = @(0, 50140)   # 50140 is the question "Stay signed in?", a normal step

function ConvertTo-SignInRow {
    # One sign-in. The network address, city and device are left out: only the country can explain a block.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Node)
    $status = Get-PropertyValue $Node 'status'
    $code = 0
    $isKnown = [int]::TryParse([string](Get-PropertyValue $status 'errorCode' ''), [ref]$code)
    $known = $script:SignInCode[$code]
    $policies = @(@(Get-PropertyValue $Node 'appliedConditionalAccessPolicies' @()) | Where-Object { (Get-PropertyValue $_ 'result' '') -eq 'failure' } |
            ForEach-Object { Get-FieldText $_ 'displayName' })
    $product = $script:SignInProduct[[string](Get-PropertyValue $Node 'resourceId' '')]
    if (-not $product) { $product = $script:SignInProduct[[string](Get-PropertyValue $Node 'appId' '')] }
    return [pscustomobject]@{
        Kind = 'Failed sign-in'
        TimeUtc = "$((ConvertTo-UtcDate -Value (Get-PropertyValue $Node 'createdDateTime'))?.ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture))"
        App = Get-FieldText $Node 'appDisplayName'; Resource = Get-FieldText $Node 'resourceDisplayName'; System = [string]$product
        Code = $isKnown ? $code : -1
        Meaning = $known ? $known[0] : (Get-FieldText $status 'failureReason' 200)
        Action = $known ? $known[1] : 'Look up the code on the page in Link.'
        Country = Get-FieldText (Get-PropertyValue $Node 'location') 'countryOrRegion' 10
        Policy = $policies -join '; '
        Link = $code -in 53000, 53001, 53002, 53003, 50131, 530032 ? $script:Learn.Policy : $script:Learn.SignIn
    }
}

function Get-SignInResult {
    <#
    .SYNOPSIS
        The sign-in layer of each product from the last 7 days, and the newest failed sign-ins.
    .DESCRIPTION
        Only the newest sign-in to a product counts. A failure before a good sign-in is only a fact. Interactive sign-ins
        only: a block that happens without a page isn't here, so "none found" is no proof.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [string]$TenantId, [Parameter(Mandatory)][pscustomobject]$Person, [Parameter(Mandatory)][string[]]$System)
    $result = [pscustomobject]@{ Layers = @(); Failures = @() }
    try {
        if (-not $Person.Id) { throw (New-D365Error -Status 'not-found' -Message 'The account is not known, so its sign-ins were not read.') }
        $read = Invoke-D365TenantRead -Config $Config -TenantId $TenantId -Read PersonSignIns -Value $Person.Id
        $rows = @($read.Items | ForEach-Object { ConvertTo-SignInRow -Node $_ })
    } catch {
        $reason = Get-D365ErrorStatus -ErrorRecord $_
        $because = $_.Exception.Message + ($reason -eq 'access-denied' ? ' The sign-in log needs Microsoft Entra ID P1 or P2, and a role such as Reports Reader or Global Reader.' : '')
        $result.Layers = @(New-UnreadLayer -Layer 'Sign-in' -Because $because -Reason $reason)
        return $result
    }
    $result.Failures = @($rows | Where-Object { $_.Code -notin $script:SignInExpected } | Select-Object -First 5)
    # Version 1.0 of the log has no field for the environment or for the tenant of the product.
    # https://learn.microsoft.com/entra/identity/monitoring-health/concept-interactive-sign-ins#passthrough-sign-ins
    $where = ' The log doesn''t say to which environment: it can be another one, also of another organization.'
    $result.Layers = @(foreach ($name in $System) {
            $newest = $rows | Where-Object System -EQ $name | Select-Object -First 1
            if (-not $newest) {
                New-AccessLayer -Layer 'Sign-in' -System $name -Status 'no data' -ReadAs $read.ReadAs `
                    -Detail "The log has no sign-in of this person to this product in the last 7 days$($read.Complete ? '' : ' (only the newest 100 were read)'). It has only sign-ins with a page, and new ones can come later."
            } elseif ($newest.Code -in $script:SignInExpected) {
                New-AccessLayer -Layer 'Sign-in' -System $name -Status 'ok' -ReadAs $read.ReadAs -Detail "The newest sign-in to $($newest.App) worked ($($newest.TimeUtc) UTC).$where"
            } else {
                New-AccessLayer -Layer 'Sign-in' -System $name -Status ($newest.Code -in $script:SignInBlock ? 'blocked' : 'no data') -ReadAs $read.ReadAs `
                    -Action $newest.Action -Link $newest.Link -Detail (
                    "The newest sign-in to $($newest.App) failed at $($newest.TimeUtc) UTC with code $($newest.Code): $($newest.Meaning)." +
                    ($newest.Country ? " Country: $($newest.Country)." : '') + ($newest.Policy ? " Policy: $($newest.Policy)." : '') + $where)
            }
        })
    return $result
}

#endregion

#region Licenses

# Service plans that open a product, with the names from https://learn.microsoft.com/entra/identity/users/licensing-service-plan-reference
$script:ServicePlan = @{
    DYN365_FINANCIALS_BUSINESS = @('BusinessCentral', 'Business Central Essentials'); DYN365_BUSCENTRAL_PREMIUM = @('BusinessCentral', 'Business Central Premium')
    DYN365_BUSCENTRAL_ESSENTIALS_ATTACH = @('BusinessCentral', 'Business Central Essentials Attach'); DYN365_FINANCIALS_TEAM_MEMBERS = @('BusinessCentral', 'Business Central Team Members')
    DYN365_FINANCIALS_ACCOUNTANT = @('BusinessCentral', 'Business Central External Accountant'); PROJECT_MADEIRA_PREVIEW_IW = @('BusinessCentral', 'Business Central for information workers (trial)')
    D365_Finance = @('FinanceOperations', 'Dynamics 365 Finance'); D365_Finance_Attach = @('FinanceOperations', 'Dynamics 365 Finance Attach')
    D365_SCM = @('FinanceOperations', 'Dynamics 365 Supply Chain Management'); D365_SCM_Attach = @('FinanceOperations', 'Dynamics 365 Supply Chain Management Attach')
    D365_SCM_Premium = @('FinanceOperations', 'Dynamics 365 Supply Chain Management Premium'); DYN365_RETAIL = @('FinanceOperations', 'Dynamics 365 Commerce')
    D365_HR_OPS = @('FinanceOperations', 'Dynamics 365 Human Resources'); D365_HR_ATTACH_OPS = @('FinanceOperations', 'Dynamics 365 Human Resources Attach')
    D365_HR_SELF_SERVICE_OPS = @('FinanceOperations', 'Dynamics 365 Human Resources Self Service'); Dynamics_365_for_Operations = @('FinanceOperations', 'Dynamics 365 for Operations')
    Dynamics_365_for_Operations_Activity = @('FinanceOperations', 'Dynamics 365 Operations - Activity')
    Dynamics_365_for_Operations_Team_members = @('FinanceOperations', 'Dynamics 365 Team Members (F&O)')
    D365_ProjectOperations = @('FinanceOperations', 'Dynamics 365 Project Operations'); D365_ProjectOperationsAttach = @('FinanceOperations', 'Dynamics 365 Project Operations Attach')
    D365_ProjectOperationsCDS = @('Dataverse', 'Dynamics 365 Project Operations (Dataverse)'); D365_ProjectOperationsCDSAttach = @('Dataverse', 'Dynamics 365 Project Operations Attach (Dataverse)')
    DYN365_ENTERPRISE_P1 = @('Dataverse', 'Dynamics 365 Customer Engagement Plan'); DYN365_ENTERPRISE_SALES = @('Dataverse', 'Dynamics 365 Sales Enterprise')
    DYN365_SALES_PRO = @('Dataverse', 'Dynamics 365 Sales Professional'); D365_SALES_ENT_ATTACH = @('Dataverse', 'Dynamics 365 Sales Enterprise Attach')
    D365_SALES_PRO_ATTACH = @('Dataverse', 'Dynamics 365 Sales Professional Attach'); DYN365_ENTERPRISE_CUSTOMER_SERVICE = @('Dataverse', 'Dynamics 365 Customer Service')
    DYN365_CUSTOMER_SERVICE_PRO = @('Dataverse', 'Dynamics 365 Customer Service Professional'); DYN365_ENTERPRISE_FIELD_SERVICE = @('Dataverse', 'Dynamics 365 Field Service')
    DYN365_TEAM_MEMBERS = @('Dataverse', 'Dynamics 365 Team Members'); DYN365_ENTERPRISE_TEAM_MEMBERS = @('Dataverse', 'Dynamics 365 Team Members')
    DYN365_CDS_FINANCE = @('Dataverse', 'Dataverse for Dynamics 365 Finance'); DYN365_CDS_SUPPLYCHAINMANAGEMENT = @('Dataverse', 'Dataverse for Supply Chain Management')
    DYN365_CDS_RETAIL = @('Dataverse', 'Dataverse for Dynamics 365 Commerce'); D365CDSforProjectOperations = @('Dataverse', 'Dataverse for Project Operations')
    POWERAPPS_PER_USER = @('Dataverse', 'Power Apps per user'); POWERAPPS_PER_APP = @('Dataverse', 'Power Apps per app'); POWERAPPS_PER_APP_NEW = @('Dataverse', 'Power Apps per app')
    POWERAPPS_P2 = @('Dataverse', 'Power Apps Plan 2'); POWERAPPS_DYN_APPS = @('Dataverse', 'Power Apps for Dynamics 365'); POWERAPPS_DYN_P2 = @('Dataverse', 'Power Apps for Dynamics 365')
    POWERAPPS_DYN_TEAM = @('Dataverse', 'Power Apps for Dynamics 365 Team Members'); POWERAPPS_DEV_VIRAL = @('Dataverse', 'Power Apps for Developer'); POWERAPPS_P2_VIRAL = @('Dataverse', 'Power Apps trial')
}

function Get-LicenseLayer {
    <#
    .SYNOPSIS
        The licenses of the person that matter for each product. A fact, never a judgement of what the person may use.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Used in the script block')]
    param([Parameter(Mandatory)][pscustomobject]$Config, [string]$TenantId, [Parameter(Mandatory)][pscustomobject]$Person, [Parameter(Mandatory)][string[]]$System)
    if (-not $Person.Id) { return New-UnreadLayer -Layer 'License' -Because 'The account is not known, so its licenses were not read.' -Reason 'not-found' }
    Invoke-LayerRead -LayerName 'License' -Script {
        $read = Invoke-D365TenantRead -Config $Config -TenantId $TenantId -Read PersonLicenses -Value $Person.Id
        if (-not $read.Complete) { throw (New-D365Error -Status 'failed' -Message $read.Note) }
        $plans = @(foreach ($license in $read.Items) {
                $sku = Get-FieldText $license 'skuPartNumber'
                foreach ($plan in (Get-ListAnswer -Answer $license -Key 'servicePlans' -What "the license $sku").Rows) {
                    $name = Get-FieldText $plan 'servicePlanName'
                    $known = $script:ServicePlan[$name.Trim()]
                    # Parts of other licenses, such as storage or Power Apps in Microsoft 365, don't open these products alone.
                    $isOther = -not $known -and $name -match '(?i)\A(DYN365|D365|DYNAMICS_365|CRM|POWERAPPS|PROJECT_MADEIRA)' -and
                    $name -notmatch '(?i)_CDS_|REGULATORY|_FP_|PORTALS|CAPACITY|STORAGE|INSTANCE|_ENVIRONMENT|Sandbox'
                    if (-not $known -and -not $isOther) { continue }
                    [pscustomobject]@{
                        System = $known ? $known[0] : ''; Name = $known ? $known[1] : $name; Sku = $sku; State = Get-FieldText $plan 'provisioningStatus'
                        IsBasic = $name -match '(?i)\APOWERAPPS_O365'
                    }
                }
            })
        $knownSkus = @($plans | Where-Object System | ForEach-Object Sku)
        foreach ($name in $System | Where-Object { $_ -ne 'AzureDevOps' }) {
            $own = @($plans | Where-Object System -EQ $name)
            $active = @($own | Where-Object State -EQ 'Success' | ForEach-Object { "$($_.Name) [$($_.Sku)]" } | Sort-Object -Unique)
            $off = @($own | Where-Object State -EQ 'Disabled' | ForEach-Object { "$($_.Name) [$($_.Sku)]: $($_.State)" } | Sort-Object -Unique)
            # In another state, Microsoft has not made the part ready. Nobody turned it off, and nobody can turn it on:
            # https://learn.microsoft.com/graph/api/resources/serviceplaninfo
            $waiting = @($own | Where-Object State -NotIn 'Success', 'Disabled' | ForEach-Object { "$($_.Name) [$($_.Sku)]: $($_.State)" } | Sort-Object -Unique)
            $basic = $name -eq 'Dataverse' -and @($plans | Where-Object { $_.IsBasic -and $_.State -eq 'Success' }).Count -gt 0
            # A license with a known part is understood. Only a license without one can open something unexpected.
            $other = @($plans | Where-Object { -not $_.System -and -not $_.IsBasic -and $_.Sku -notin $knownSkus } | ForEach-Object { "$($_.Name) [$($_.Sku)]" } | Sort-Object -Unique)
            $shared = @{ Layer = 'License'; System = $name; ReadAs = $read.ReadAs }
            if ($active.Count -gt 0) {
                New-AccessLayer @shared -Status 'ok' -Value $active -Detail "Assigned: $(Format-ValueList $active). This is what is assigned, not whether it is enough for the person's work."
            } elseif ($off.Count -gt 0) {
                New-AccessLayer @shared -Status 'blocked' -Link $script:Learn.License -Detail "The license is assigned, but the part for this product isn't active: $(Format-ValueList $off)." `
                    -Action 'A license administrator opens the person in the Microsoft 365 admin center, Licenses and apps, and turns this part on.'
            } elseif ($waiting.Count -gt 0) {
                New-AccessLayer @shared -Status 'no data' -Link 'https://learn.microsoft.com/graph/api/resources/serviceplaninfo' -Detail (
                    "The license is assigned, but Microsoft reports the part for this product as not ready: $(Format-ValueList $waiting). " +
                    'This check doesn''t know whether the product lets the person in.')
            } elseif ($other.Count -gt 0) {
                New-AccessLayer @shared -Status 'no data' -Link $script:Learn.ServicePlans -Detail "This check doesn't know what these service plans open: $(Format-ValueList $other)."
            } else {
                New-AccessLayer @shared -Status 'missing' -Link $script:Learn.License -Detail (
                    "No license for $($script:SystemTitle[$name]) is assigned" + ($basic ? ', only Power Apps from Microsoft 365. Microsoft adds such a user only when the person opens the environment.' : '.') +
                    ' An environment can also have licenses of its own (per app or pay-as-you-go), which this check doesn''t read.') `
                    -Action ('A license administrator assigns the right license in this tenant.' + ($Person.Type -eq 'Guest' ? ' For a guest, a license in the home tenant doesn''t count for Dynamics 365.' : '') +
                    ($Person.UsageLocation ? '' : ' The account has no usage location, which must be set first.'))
            }
        }
    }
}

function Set-LicenseWeight {
    # A missing license is only a fact when it can't be the reason: the product works without it, or doesn't check it.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory)][object[]]$Layer, [Parameter(Mandatory)][string]$EnvironmentType, [string[]]$AdminRoles = @())
    foreach ($license in $Layer | Where-Object Layer -EQ 'License') {
        $isOk = { param($Name) @($Layer | Where-Object { $_.Layer -eq $Name -and $_.System -eq $license.System -and $_.Status -eq 'ok' }).Count -gt 0 }
        $because = switch ($license.System) {
            # https://learn.microsoft.com/dynamics365/fin-ops-core/dev-itpro/sysadmin/prepare-for-user-validation
            'FinanceOperations' { if ($EnvironmentType -ne 'production') { 'F&O checks the licenses of users only in production.' } }
            'Dataverse' { if ((& $isOk 'User') -and (& $isOk 'Roles')) { 'The person is enabled here and has a role without it, so this isn''t shown as the reason.' } }
            'BusinessCentral' {
                $internal = @($AdminRoles | Where-Object { $_ -in $script:BcAdminRole })
                if ($internal.Count -gt 0) { "The person is an administrator ($($internal -join ', '))." }
            }
        }
        if ($because) {
            $license.Needed = $false
            $license.Detail = "$($license.Detail) $because"
        }
    }
}

#endregion

#region The group of the environment

function Get-EnvironmentGroup {
    # The security group that an environment is limited to. State is group, none or unread.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Entry, [Parameter(Mandatory)][string]$System)
    $result = [pscustomobject]@{ System = $System; State = 'unread'; Id = ''; Name = ''; Because = ''; Reason = 'failed'; ReadAs = '' }
    $empty = '', '00000000-0000-0000-0000-000000000000'
    try {
        if ($System -eq 'BusinessCentral') {
            $read = Invoke-BcAdminRead -Config $Config -Environment $Entry.Name -Read SecurityGroup
            $result.ReadAs = $read.ReadAs
            if ($read.Answer -isnot [System.Collections.IDictionary] -or -not $read.Answer.Contains('id')) {
                throw (New-D365Error -Status 'failed' -Message 'The admin center returned an unexpected answer for the group.')
            }
            $id = [string]$read.Answer['id']
            $result.Name = Get-FieldText $read.Answer 'displayName'
        } else {
            # Microsoft documents securityGroupId for one environment, so an answer without a group means "no group". The admin
            # list of environments (Read Environments) isn't documented, and says nothing when the field is missing.
            $open = Open-D365Environment -Config $Config -Environment $Entry.Name
            try { $result.ReadAs = $open.Session.ReadAs } finally { Remove-D365AdminSession -Session $open.Session }
            $id = $open.Fact.SecurityGroupId -eq 'none' ? '' : $open.Fact.SecurityGroupId
        }
        # Another form of the ID is another form of the answer, never a group that the person isn't in.
        if ($id -and $id -notmatch '\A[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\z') {
            throw (New-D365Error -Status 'failed' -Message 'The service returned an unexpected answer for the group of the environment.')
        }
        $result.State = $id -in $empty ? 'none' : 'group'
        $result.Id = $id
    } catch {
        $result.Because = $_.Exception.Message
        $result.Reason = Get-D365ErrorStatus -ErrorRecord $_
    }
    return $result
}

function Get-GroupLayer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [string]$TenantId, [Parameter(Mandatory)][pscustomobject]$Person,
        [Parameter(Mandatory)][pscustomobject]$Group, [Parameter(Mandatory)][pscustomobject]$Membership
    )
    $shared = @{ Layer = 'Environment group'; System = $Group.System }
    if ($Group.State -eq 'unread') { return New-UnreadLayer @shared -Because $Group.Because -Reason $Group.Reason -ReadAs $Group.ReadAs }
    if ($Group.State -eq 'none') { return New-AccessLayer @shared -Status 'ok' -ReadAs $Group.ReadAs -Detail 'The environment is not limited to a group.' }
    if ($Membership.Error) { return New-UnreadLayer @shared -Because $Membership.Error -Reason $Membership.Reason -ReadAs $Membership.ReadAs }
    $shared.ReadAs = $Membership.ReadAs
    $isBc = $Group.System -eq 'BusinessCentral'
    $name = $Group.Name ? $Group.Name : [string]$Membership.Names[$Group.Id]
    $title = $name ? "'$name' ($($Group.Id))" : $Group.Id
    if ($Membership.Groups -contains $Group.Id) {
        $detail = "The person is a member of the group of this environment, $title."
        if (-not $isBc) {
            # Members of a group inside the group aren't added to the environment before they open it.
            try {
                $direct = Invoke-D365TenantRead -Config $Config -TenantId $TenantId -Read PersonDirectMemberships -Value $Person.Id
                $isDirect = @($direct.Items | Where-Object { [string](Get-PropertyValue $_ 'id' '') -eq $Group.Id }).Count -gt 0
                if (-not $isDirect -and $direct.Complete) { $detail = "The person is in the group of this environment, $title, only through another group. Microsoft adds such a person only when they open the environment." }
            } catch { $detail += ' Whether directly or through another group was not read.' }
        }
        return New-AccessLayer @shared -Status 'ok' -Detail $detail -Value @('Member of the group of the environment')
    }
    # https://learn.microsoft.com/power-platform/admin/control-user-access: a Dynamics 365 Administrator must be in the group.
    $free = @($Membership.AdminRoles | Where-Object { $_ -in ($isBc ? $script:BcAdminRole : @('Global Administrator', 'Power Platform Administrator')) })
    if ($free.Count -gt 0) { return New-AccessLayer @shared -Status 'ok' -Detail "The person is not in the group of this environment, $title, but doesn't need it as $($free -join ', ')." }
    if (-not $Membership.Complete) { return New-UnreadLayer @shared -Because 'Only a part of the groups of the person was read.' }
    return New-AccessLayer @shared -Status 'missing' -Link ($isBc ? $script:Learn.BcGroup : $script:Learn.Group) -Detail "The environment is limited to the group $title, and the person is not a member." `
        -Action "An owner of the group, or a groups administrator, adds the person to the group $title."
}

#endregion

#region Users and roles in the products

function Assert-OtherUserVisible {
    # No row can also mean that the reading account sees only itself. So a user is missing only if others are visible.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][hashtable]$Query, [Parameter(Mandatory)][string]$What)
    if ((Read-AccessRow -Session $Session -Query $Query).Count -lt 2) {
        throw (New-D365Error -Status 'access-denied' -Message "Nothing was found, but this account also sees no other $What. It may not be allowed to read them.")
    }
}

$script:AccessMode = @{ 0 = 'Read-Write'; 1 = 'Administrative'; 2 = 'Read'; 3 = 'Support User'; 4 = 'Non-interactive'; 5 = 'Delegated Admin' }
# https://learn.microsoft.com/power-apps/maker/model-driven-apps/app-visibility-privileges
$script:EveryAppRole = 'System Administrator', 'System Customizer', 'Environment Maker'

function Get-DataverseUserLayer {
    # State.UserId is set when the user exists, so that the roles can be read.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Person, [Parameter(Mandatory)][hashtable]$State)
    $shared = @{ Layer = 'User'; System = 'Dataverse' }
    $fields = 'systemuserid', 'domainname', 'azureactivedirectoryobjectid', 'isdisabled', 'accessmode', '_businessunitid_value'
    # A filter, never systemusers(azureactivedirectoryobjectid=...): that GET would add the person.
    $rows = @()
    if ($Person.Id) { $rows = Read-AccessRow -Session $Session -Query @{ Entity = 'systemusers'; Select = $fields; Where = @("azureactivedirectoryobjectid eq guid:$($Person.Id)"); Top = 2 } }
    if ($rows.Count -eq 0) {
        foreach ($address in $Person.Address) {
            foreach ($field in 'domainname', 'internalemailaddress') {
                if ($rows.Count -eq 0) { $rows = Read-AccessRow -Session $Session -Query @{ Entity = 'systemusers'; Select = $fields; Where = @("$field eq text:$address"); Top = 2 } }
            }
        }
        if ($rows.Count -gt 0 -and $Person.Id) {
            $linked = [string](Get-PropertyValue $rows[0] 'azureactivedirectoryobjectid' '')
            return New-AccessLayer @shared -Status 'blocked' -Link $script:Learn.EnableUser -Detail (
                $linked ? "A user with this address exists, but it belongs to another account in Microsoft Entra (object ID $(ConvertTo-OneLine -Text $linked)). The account was probably deleted and created again." :
                'A user with this address exists, but it isn''t connected to an account in Microsoft Entra. Such a user usually comes from a data import and can''t sign in.') `
                -Action 'A Power Platform administrator adds the person to the environment again, and checks which of the two users has the records and roles.'
        }
    }
    if ($rows.Count -eq 0) {
        Assert-OtherUserVisible -Session $Session -What 'users' -Query @{ Entity = 'systemusers'; Select = @('systemuserid'); Top = 2 }
        return New-AccessLayer @shared -Status 'missing' -Link $script:Learn.AddUser -Detail 'The person is not a user in this environment.' `
            -Action 'When the account, license and group are fine, the person opens the environment once, or an administrator adds the person in the Power Platform admin center (Settings, Users, Add user).'
    }
    $row = $rows[0]
    $State.UserId = [string](Get-PropertyValue $row 'systemuserid' '')
    $disabled = Get-PropertyValue $row 'isdisabled'
    $mode = Get-PropertyValue $row 'accessmode'
    $modeName = $null -ne $mode -and $script:AccessMode.ContainsKey([int]$mode) ? $script:AccessMode[[int]$mode] : 'unknown'
    $unit = Get-FieldText $row "_businessunitid_value$($script:LabelSuffix)"
    $facts = "Access mode: $modeName", "Business unit: $unit"
    if ($disabled -isnot [bool]) { return New-AccessLayer @shared -Status 'no data' -Detail 'The user exists, but the answer doesn''t say whether it is enabled.' -Value $facts }
    if ($disabled) {
        return New-AccessLayer @shared -Status 'blocked' -Link $script:Learn.EnableUser -Value $facts -Detail "The user exists, but is disabled. $($facts -join '. ')." `
            -Action 'Microsoft disables a user who lost the license, the group of the environment or the account. An administrator corrects that first. The user is enabled again when the person opens the environment.'
    }
    if ($modeName -in 'Administrative', 'Non-interactive', 'Support User') {
        return New-AccessLayer @shared -Status 'blocked' -Link $script:Learn.AdminMode -Value $facts -Detail "The user is enabled, but the access mode is $modeName. $(
            $modeName -eq 'Administrative' ? 'It opens only the administration, not the apps and their data.' : 'It can''t open the apps.')" `
            -Action ($modeName -eq 'Administrative' ? 'A license administrator assigns a license to this administrator. Then the mode changes to Read-Write.' : 'An administrator checks why this user has this access mode.')
    }
    return New-AccessLayer @shared -Status 'ok' -Detail "The user is enabled. $($facts -join '. ')." -Value $facts
}

function ConvertTo-RoleItem {
    # Each business unit has its own copy of a role. RootId is the same in all of them.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Row, [string]$Team = '')
    $root = [string](Get-PropertyValue $Row '_parentrootroleid_value' '')
    return [pscustomobject]@{ Name = Get-FieldText $Row 'name'; RootId = $root ? $root : [string](Get-PropertyValue $Row 'roleid' ''); Team = $Team }
}

function Get-DataverseRole {
    <#
    .SYNOPSIS
        The roles of one user, directly and through teams.
    .DESCRIPTION
        RetrieveAadUserRoles also knows teams of Microsoft Entra groups that the person hasn't used yet. If it fails, or
        finds nothing, the roles and teams of the user are read one by one. Microsoft doesn't say whether the function changes
        anything, so it is called only for a person who already is a user.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Person, [Parameter(Mandatory)][string]$UserId)
    $note = 'The account in Microsoft Entra is not known.'
    $roles = @()
    if ($Person.Id) {
        $note = ''
        try {
            $roles = @(Read-UserRow -Session $Session -Read AllRoles -Id $Person.Id | ForEach-Object {
                    # The team is in a field such as t_x002e_name, with the point of "t.name" encoded.
                    $row = $_
                    $teamKey = @($row.get_Keys() | Where-Object { $_ -match '\At(\.|_x002e_)name\z' }) | Select-Object -First 1
                    ConvertTo-RoleItem -Row $row -Team ($teamKey ? (Get-FieldText $row $teamKey) : '')
                })
            # A role that the person has directly and through a team comes only once, with the team (seen in a real environment).
            if ($roles.Count -gt 0) { $roles += @(foreach ($row in Read-UserRow -Session $Session -Read DirectRoles -Id $UserId) { ConvertTo-RoleItem -Row $row }) }
        } catch { $note = $_.Exception.Message }
    }
    if ($roles.Count -eq 0) {
        $roles = @(
            foreach ($row in Read-UserRow -Session $Session -Read DirectRoles -Id $UserId) { ConvertTo-RoleItem -Row $row }
            foreach ($team in Read-UserRow -Session $Session -Read Teams -Id $UserId) {
                foreach ($row in Read-UserRow -Session $Session -Read TeamRoles -Id ([string](Get-PropertyValue $team 'teamid' ''))) {
                    ConvertTo-RoleItem -Row $row -Team (Get-FieldText $team 'name')
                }
            }
        )
    }
    return [pscustomobject]@{ Roles = @($roles | Sort-Object Name, Team -Unique); Complete = -not $note; Note = $note }
}

function Get-DataverseRoleLayer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][pscustomobject]$Person, [Parameter(Mandatory)][hashtable]$State)
    $found = Get-DataverseRole -Session $Session -Person $Person -UserId $State.UserId
    $State.Roles = $found
    $names = @($found.Roles | ForEach-Object { $_.Team ? "$($_.Name) (team $($_.Team))" : $_.Name })
    $part = $found.Complete ? '' : " Roles through a team of a Microsoft Entra group may be missing in this list: $($found.Note)"
    if ($names.Count -gt 0) {
        return New-AccessLayer -Layer 'Roles' -System 'Dataverse' -Status 'ok' -Value $names -Partial (-not $found.Complete) -Detail "$(Format-ValueList $names).$part"
    }
    if ($part) { throw (New-D365Error -Status 'failed' -Message "No role was found, but not everything was read.$part") }
    return New-AccessLayer -Layer 'Roles' -System 'Dataverse' -Status 'missing' -Link $script:Learn.AssignRole -Detail 'The user has no security role, neither directly nor through a team.' `
        -Action 'A system administrator of the environment assigns a security role, or adds the person to a team that has one.'
}

function Find-AccessApp {
    # One model-driven app by its name or unique name. Throws when there isn't exactly one.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$App)
    $rows = @()
    foreach ($condition in "name eq text:$App", "uniquename eq text:$App", "name contains text:$App") {
        if ($rows.Count -eq 0) { $rows = Read-AccessRow -Session $Session -Query @{ Entity = 'appmodules'; Select = @('appmoduleid', 'name', 'uniquename'); Where = @($condition); Top = 10 } }
    }
    if ($rows.Count -eq 0) {
        throw (New-D365Error -Status 'not-found' -Message (
                'This account sees no model-driven app with this name. If it is a canvas app: Microsoft documents no REST API that says who it is shared with. ' +
                "An administrator sees it in the Power Platform admin center: the environment, Resources, Power Apps, the app, Share. $($script:Learn.ShareCanvas)"))
    }
    if ($rows.Count -gt 1) {
        $names = @($rows | ForEach-Object { "$(Get-FieldText $_ 'name') [$(Get-FieldText $_ 'uniquename')]" })
        throw (New-D365Error -Status 'several-found' -Message "Several apps match. Use the unique name: $(Format-ValueList $names 10).")
    }
    $id = [string](Get-PropertyValue $rows[0] 'appmoduleid' '')
    $roles = @(foreach ($row in Read-UserRow -Session $Session -Read AppRoles -Id $id) { ConvertTo-RoleItem -Row $row })
    return [pscustomobject]@{ Id = $id; Name = Get-FieldText $rows[0] 'name'; Roles = @($roles | Sort-Object RootId -Unique | Sort-Object Name) }
}

function Get-AppLayer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Session, [Parameter(Mandatory)][string]$App, [Parameter(Mandatory)][hashtable]$State)
    $found = Find-AccessApp -Session $Session -App $App
    if (-not $State.Roles) { throw (New-D365Error -Status 'not-found' -Message 'The roles of the person were not read, so they can''t be compared with the roles of the app.') }
    $shared = @{ Layer = 'App'; System = 'Dataverse' }
    $appRoles = @($found.Roles | ForEach-Object Name)
    $common = @($State.Roles.Roles | Where-Object { $_.RootId -in @($found.Roles | ForEach-Object RootId) } | ForEach-Object Name | Sort-Object -Unique)
    if ($common.Count -gt 0) { return New-AccessLayer @shared -Status 'ok' -Detail "The app '$($found.Name)' is shared with a role of the person: $(Format-ValueList $common)." }
    $every = @($State.Roles.Roles | Where-Object { $_.Name -in $script:EveryAppRole } | ForEach-Object Name | Sort-Object -Unique)
    if ($every.Count -gt 0) { return New-AccessLayer @shared -Status 'ok' -Link $script:Learn.AppPrivileges -Detail "The person has $($every -join ', '), which opens every model-driven app." }
    if (-not $State.Roles.Complete) { throw (New-D365Error -Status 'failed' -Message 'The roles of the person were read only in part, and none of them is a role of the app.') }
    return New-AccessLayer @shared -Status 'missing' -Link $script:Learn.ShareApp -Detail (
        "The app '$($found.Name)' is shared with these roles: $($appRoles.Count -gt 0 ? (Format-ValueList $appRoles) : 'none'). The person has none of them. " +
        'A custom role that can create and change model-driven apps opens every app too, and this check doesn''t read what a role allows.') `
        -Action 'A system administrator assigns one of these roles, or shares the app with a role that the person has.'
}

function Get-DataverseLayer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Entry, [Parameter(Mandatory)][pscustomobject]$Person, [string]$App)
    $wanted = @('User', 'Roles') + @($App ? 'App' : @())
    $isGuest = $Person.Type -eq 'Guest' -or $Person.SignInName -like '*#EXT#@*'
    if ($isGuest) { $wanted = @('Guest setting') + $wanted }
    $connection = $null
    try { $connection = New-D365DataSession -Config $Config -Environment $Entry.Name -System Dataverse }
    catch {
        foreach ($name in $wanted) { New-UnreadLayer -Layer $name -System 'Dataverse' -Because $_.Exception.Message -Reason (Get-D365ErrorStatus -ErrorRecord $_) }
        return
    }
    try {
        $account = Get-ReaderText -Session $connection
        $state = @{ UserId = ''; Roles = $null }
        if ($isGuest) {
            Invoke-LayerRead -LayerName 'Guest setting' -SystemName 'Dataverse' -Reader $account -Script {
                $rows = Read-AccessRow -Session $connection -Query @{ Entity = 'organizations'; Select = @('restrictGuestUserAccess'); Top = 1 }
                $isClosed = $rows.Count -gt 0 ? (Get-PropertyValue $rows[0] 'restrictGuestUserAccess') : $null
                if ($isClosed -isnot [bool]) { New-AccessLayer -Layer 'Guest setting' -System 'Dataverse' -Status 'no data' -Detail 'The environment doesn''t say whether guests are allowed.' }
                elseif ($isClosed) {
                    New-AccessLayer -Layer 'Guest setting' -System 'Dataverse' -Status 'blocked' -Link $script:Learn.Guest -Detail 'The person is a guest, and this environment doesn''t let guests use Dataverse.' `
                        -Action 'A Power Platform administrator decides whether guests may use this environment (Security, Identity and access, Guest access), or the person gets an own account in the tenant.'
                } else { New-AccessLayer -Layer 'Guest setting' -System 'Dataverse' -Status 'ok' -Detail 'This environment lets guests use Dataverse.' }
            }
        }
        $user = @(Invoke-LayerRead -LayerName 'User' -SystemName 'Dataverse' -Reader $account -Script { Get-DataverseUserLayer -Session $connection -Person $Person -State $state })
        $user
        if ($state.UserId) {
            Invoke-LayerRead -LayerName 'Roles' -SystemName 'Dataverse' -Reader $account -Script { Get-DataverseRoleLayer -Session $connection -Person $Person -State $state }
        } else {
            New-UnreadRoleLayer -System 'Dataverse' -UserLayer $user -ReadAs $account -Because 'There is no usable user in the environment yet, so there are no roles to read.'
        }
        if ($App) { Invoke-LayerRead -LayerName 'App' -SystemName 'Dataverse' -Reader $account -Script { Get-AppLayer -Session $connection -App $App -State $state } }
    } finally { Remove-D365DataSession -Session $connection }
}

function Get-FoLayer {
    <#
    .SYNOPSIS
        The F&O user and its roles, from the entities SystemUsers and SecurityUserRoles. UNDOCUMENTED: Microsoft has no page
        about these entities or their fields. Another form of answer ends as "not read".
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Used in the script block')]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Entry, [Parameter(Mandatory)][pscustomobject]$Person)
    $connection = $null
    try { $connection = New-D365DataSession -Config $Config -Environment $Entry.Name -System FinanceOperations }
    catch {
        foreach ($name in 'User', 'Roles') { New-UnreadLayer -Layer $name -System 'FinanceOperations' -Because $_.Exception.Message -Reason (Get-D365ErrorStatus -ErrorRecord $_) }
        return
    }
    try {
        $account = Get-ReaderText -Session $connection
        $state = @{ UserId = '' }
        $user = @(Invoke-LayerRead -LayerName 'User' -SystemName 'FinanceOperations' -Reader $account -Script {
            $shared = @{ Layer = 'User'; System = 'FinanceOperations' }
            $rows = @()
            foreach ($field in 'Alias', 'Email') {
                foreach ($address in $Person.Address) {
                    if ($rows.Count -gt 0) { continue }
                    $rows = Read-AccessRow -Session $connection -Query @{
                        Entity = 'SystemUsers'; Select = @('UserID', 'Alias', 'Enabled', 'Company'); Where = @("$field eq text:$address"); Top = 5; AllCompanies = $true
                    }
                }
            }
            if ($rows.Count -eq 0) {
                Assert-OtherUserVisible -Session $connection -What 'F&O users' -Query @{ Entity = 'SystemUsers'; Select = @('UserID'); Top = 2; AllCompanies = $true }
                return New-AccessLayer @shared -Status 'missing' -Link $script:Learn.FoUser -Detail "F&O has no user with the email $($Person.Address -join ' or ')." `
                    -Action 'An F&O system administrator adds the user (System administration, Users, Users), with the email of the account and the right provider. A guest needs the provider of the home organization.'
            }
            $isOn = { param($Row) [string](Get-PropertyValue $Row 'Enabled' '') -in 'True', 'Yes' }
            $row = @($rows | Where-Object { & $isOn $_ }) + $rows | Select-Object -First 1
            $state.UserId = [string](Get-PropertyValue $row 'UserID' '')
            $facts = "User ID: $(Get-FieldText $row 'UserID')", "Company: $(Get-FieldText $row 'Company')"
            $more = $rows.Count -gt 1 ? " $($rows.Count) users have this email." : ''
            $enabled = [string](Get-PropertyValue $row 'Enabled' '')
            if ($enabled -in 'True', 'Yes') { New-AccessLayer @shared -Status 'ok' -Detail "The user is enabled. $($facts -join '. ').$more" -Value $facts[1] }
            elseif ($enabled -in 'False', 'No') {
                New-AccessLayer @shared -Status 'blocked' -Link $script:Learn.FoUser -Detail "The user exists, but is not enabled. $($facts -join '. ').$more" -Value $facts[1] `
                    -Action 'An F&O system administrator sets Enabled on the user.'
            } else { New-AccessLayer @shared -Status 'no data' -Detail "The user exists, but the answer doesn't say whether it is enabled.$more" }
        })
        $user
        if (-not $state.UserId) {
            New-UnreadRoleLayer -System 'FinanceOperations' -UserLayer $user -ReadAs $account -Because 'There is no user in F&O yet, so there are no roles to read.'
            return
        }
        Invoke-LayerRead -LayerName 'Roles' -SystemName 'FinanceOperations' -Reader $account -Script {
            $rows = Read-AccessRow -Session $connection -Query @{
                Entity = 'SecurityUserRoles'; Select = @('SecurityRoleIdentifier', 'SecurityRoleName', 'AssignmentStatus'); Where = @("UserId eq text:$($state.UserId)"); Top = 500; AllCompanies = $true
            }
            if ($rows.Count -eq 0) {
                Assert-OtherUserVisible -Session $connection -What 'role assignments' -Query @{ Entity = 'SecurityUserRoles'; Select = @('SecurityRoleIdentifier'); Top = 2; AllCompanies = $true }
            }
            $name = { param($Row) $text = Get-FieldText $Row 'SecurityRoleName'; $text ? $text : (Get-FieldText $Row 'SecurityRoleIdentifier') }
            $active = @($rows | Where-Object { (Get-FieldText $_ 'AssignmentStatus') -in '', 'Enabled' } | ForEach-Object { & $name $_ } | Sort-Object -Unique)
            $off = @($rows | Where-Object { (Get-FieldText $_ 'AssignmentStatus') -notin '', 'Enabled' } | ForEach-Object { "$(& $name $_) ($(Get-FieldText $_ 'AssignmentStatus'))" } | Sort-Object -Unique)
            $offText = $off.Count -gt 0 ? " Assigned, but not active: $(Format-ValueList $off)." : ''
            if ($active.Count -gt 0) {
                New-AccessLayer -Layer 'Roles' -System 'FinanceOperations' -Status 'ok' -Value $active -Partial ($rows.Count -gt 500) `
                    -Detail "$(Format-ValueList $active).$offText Whether a role is limited to some companies isn't read."
            } else {
                New-AccessLayer -Layer 'Roles' -System 'FinanceOperations' -Status 'missing' -Link $script:Learn.FoRole -Detail "The user has no active security role.$offText" `
                    -Action 'An F&O system administrator assigns a role (System administration, Users, Users, Assign roles).'
            }
        }
        # Only a fact. Microsoft documents no entity that connects users with persons, so no name is guessed here.
        New-UnreadLayer -Layer 'Person link' -System 'FinanceOperations' -Reason 'not-documented' -Needed $false `
            -Because 'Microsoft documents no entity for it. An F&O administrator sees the person on the page Users. Without one, some functions such as expenses don''t work.'
    } finally { Remove-D365DataSession -Session $connection }
}

function Get-BcLayer {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Used in the script block')]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Entry, [Parameter(Mandatory)][pscustomobject]$Person)
    $connection = $null
    $company = ''
    try {
        $connection = New-D365DataSession -Config $Config -Environment $Entry.Name -System BusinessCentral
        $company = $Entry.BcCompany
        if (-not $company) {
            # The address needs a company, but the users are the same in all of them.
            $rows = Read-AccessRow -Session $connection -Query @{ Entity = 'companies'; Select = @('id'); Top = 1 }
            if ($rows.Count -eq 0) { throw (New-D365Error -Status 'access-denied' -Message 'This account sees no company, so the users can not be read.') }
            $company = [string](Get-PropertyValue $rows[0] 'id' '')
        }
    } catch {
        foreach ($name in 'User', 'Roles') { New-UnreadLayer -Layer $name -System 'BusinessCentral' -Because $_.Exception.Message -Reason (Get-D365ErrorStatus -ErrorRecord $_) }
        if ($connection) { Remove-D365DataSession -Session $connection }
        return
    }
    try {
        $account = Get-ReaderText -Session $connection
        $state = @{ UserId = '' }
        $users = @{ Api = 'microsoft/automation/v2.0'; Entity = 'users'; Company = $company }
        $user = @(Invoke-LayerRead -LayerName 'User' -SystemName 'BusinessCentral' -Reader $account -Script {
            $shared = @{ Layer = 'User'; System = 'BusinessCentral' }
            $fields = 'userSecurityId', 'userName', 'state', 'expiryDate'
            # Business Central compares letter by letter, so an address is also tried in small letters.
            $conditions = @(@($Person.Address) + @($Person.Address | ForEach-Object { $_.ToLowerInvariant() }) | Select-Object -Unique | ForEach-Object { "contactEmail eq text:$_" })
            if ($Person.Name) { $conditions += "displayName eq text:$($Person.Name)" }
            $rows = @()
            $by = ''
            foreach ($condition in $conditions) {
                if ($rows.Count -eq 0) { $rows = Read-AccessRow -Session $connection -Query ($users + @{ Select = $fields; Where = @($condition); Top = 5 }); $by = $condition.Split(' ')[0] }
            }
            if ($rows.Count -eq 0) {
                Assert-OtherUserVisible -Session $connection -What 'Business Central users' -Query ($users + @{ Select = @('userSecurityId'); Top = 2 })
                return New-AccessLayer @shared -Status 'missing' -Link $script:Learn.BcUser -Detail "No user has the contact email $($Person.Address -join ' or ')$($Person.Name ? " or the full name $($Person.Name)" : ''). The API doesn't show the email for sign-in, so look at the page Users before you add anyone." `
                    -Action 'When the license is assigned, the person signs in once, or an administrator chooses "Update Users from Microsoft 365" on the page Users.'
            }
            if ($rows.Count -gt 1) { throw (New-D365Error -Status 'several-found' -Message "$($rows.Count) users match this person. Check them on the page Users.") }
            $state.UserId = [string](Get-PropertyValue $rows[0] 'userSecurityId' '')
            $userState = Get-FieldText $rows[0] 'state'
            $expires = ConvertTo-UtcDate -Value (Get-PropertyValue $rows[0] 'expiryDate')
            $found = "User name: $(Get-FieldText $rows[0] 'userName')$($by -eq 'displayName' ? ', found by the full name' : '')."
            if ($userState -eq 'Enabled' -and $expires -and $expires.Year -gt 1 -and $expires -lt [DateTimeOffset]::UtcNow) {
                New-AccessLayer @shared -Status 'blocked' -Link $script:Learn.BcUser -Detail "The user expired on $($expires.ToString('yyyy-MM-dd')). $found" -Action 'An administrator changes the expiry date on the user card.'
            } elseif ($userState -eq 'Enabled') { New-AccessLayer @shared -Status 'ok' -Detail "The user is enabled. $found" }
            elseif ($userState -eq 'Disabled') {
                New-AccessLayer @shared -Status 'blocked' -Link $script:Learn.BcUser -Detail "The user exists, but is disabled. $found" -Action 'An administrator sets the status on the user card to Enabled.'
            } else { New-AccessLayer @shared -Status 'no data' -Detail "The user exists, but its state is '$userState'. $found" }
        })
        $user
        if (-not $state.UserId) {
            New-UnreadRoleLayer -System 'BusinessCentral' -UserLayer $user -ReadAs $account -Because 'There is no single user for this person yet, so there are no permission sets to read.'
            return
        }
        Invoke-LayerRead -LayerName 'Roles' -SystemName 'BusinessCentral' -Reader $account -Script {
            $sets = @(foreach ($row in Read-UserRow -Session $connection -Read BcPermissionSets -Id $state.UserId -Company $company) {
                    $where = Get-FieldText $row 'company'
                    "$(Get-FieldText $row 'roleId') ($($where ? $where : 'all companies'))"
                }) | Sort-Object -Unique
            $sets = @($sets)
            $note = ''
            $groups = @()
            try { $groups = @(foreach ($row in Read-UserRow -Session $connection -Read BcSecurityGroups -Id $state.UserId -Company $company) { "security group $(Get-FieldText $row 'securityGroupCode')" }) }
            catch { $note = " The security groups were not read: $($_.Exception.Message)" }
            $all = @($sets + $groups)
            if ($all.Count -gt 0) {
                New-AccessLayer -Layer 'Roles' -System 'BusinessCentral' -Status 'ok' -Value $all -Partial ([bool]$note) `
                    -Detail "Permission sets and groups: $(Format-ValueList $all).$($groups.Count -gt 0 ? ' The permission sets of a group are not listed.' : '')$note"
            } elseif ($note) { throw (New-D365Error -Status 'failed' -Message "The user has no permission set of its own.$note") }
            else {
                New-AccessLayer -Layer 'Roles' -System 'BusinessCentral' -Status 'missing' -Link $script:Learn.BcPermission -Detail 'The user has no permission set and is in no security group.' `
                    -Action 'An administrator assigns permission sets on the user card, or adds the person to a security group.'
            }
        }
    } finally { Remove-D365DataSession -Session $connection }
}

function Get-AdoLayer {
    # The access level in the organization, and the project, for each Azure DevOps entry of the configuration.
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][pscustomobject]$Person)
    if (@($Config.AzureDevOps).Count -eq 0) {
        foreach ($name in 'User', 'Project') { New-UnreadLayer -Layer $name -System 'AzureDevOps' -Reason 'not-configured' -Because 'd365-project.json has no Azure DevOps project.' }
        return
    }
    foreach ($entry in $Config.AzureDevOps) {
        $connection = $null
        $where = "$($entry.Organization)/$($entry.Project)"
        try {
            $connection = New-AdoSession -Config $Config -Entry $entry
            $account = $connection.Account
            $mine = $null
            foreach ($address in $Person.Address | Where-Object { $_ -notlike '*#EXT#*' }) {
                if ($mine) { continue }
                $answer = Get-ListAnswer -Answer (Invoke-AdoUserRead -Session $connection -Address $address) -Key 'items' -What 'the users of Azure DevOps'
                $mine = $answer.Rows | Where-Object {
                    $user = Get-PropertyValue $_ 'user'
                    $Person.Address -contains (Get-PropertyValue $user 'mailAddress' '') -or $Person.Address -contains (Get-PropertyValue $user 'principalName' '')
                } | Select-Object -First 1
                if (-not $mine -and $answer.HasMore) { throw (New-D365Error -Status 'failed' -Message 'Only a part of the users was read.') }
            }
            if (-not $mine) {
                # An account that may not read users can get an empty list. It must at least find itself.
                $self = Get-ListAnswer -Answer (Invoke-AdoUserRead -Session $connection -Address $account) -Key 'items' -What 'the users of Azure DevOps'
                if ($self.Rows.Count -eq 0) { throw (New-D365Error -Status 'access-denied' -Message 'Nothing was found, but this account doesn''t find itself either. Reading users needs a Project Collection Administrator.') }
                New-AccessLayer -Layer 'User' -System 'AzureDevOps' -Status 'missing' -ReadAs $account -Link $script:Learn.AdoUser -Detail "The organization $($entry.Organization) has no user with the email $($Person.Address -join ' or ')." `
                    -Action 'A project collection administrator adds the person (Organization settings, Users, Add users), with an access level and the project.'
                New-UnreadLayer -Layer 'Project' -System 'AzureDevOps' -Reason 'not-found' -ReadAs $account -Because "There is no user yet, so $where has nothing to read."
                continue
            }
            $level = Get-PropertyValue $mine 'accessLevel'
            $levelName = Get-FieldText $level 'licenseDisplayName'
            $state = Get-FieldText $level 'status'
            $message = Get-FieldText $level 'statusMessage' 200
            $used = "$((ConvertTo-UtcDate -Value (Get-PropertyValue $mine 'lastAccessedDate'))?.ToString('yyyy-MM-dd'))"
            $detail = "Organization $($entry.Organization): access level $($levelName ? $levelName : 'unknown'), status $($state ? $state : 'unknown').$($message ? " Azure DevOps says: $message." : '')$($used -and $used -notlike '0001*' ? " Last used: $used." : '')"
            $value = "Access level: $levelName"
            if ($state -eq 'expired' -or $levelName -match '(?i)invalid') {
                New-AccessLayer -Layer 'User' -System 'AzureDevOps' -Status 'blocked' -ReadAs $account -Value $value -Link $script:Learn.AdoSubscription -Detail "$detail The subscription behind this access level isn't valid any more." `
                    -Action 'The Visual Studio subscription is renewed, or a project collection administrator changes the access level to Basic (Organization settings, Users).'
            } elseif ($state -in 'disabled', 'deleted', 'pendingDisabled') {
                New-AccessLayer -Layer 'User' -System 'AzureDevOps' -Status 'blocked' -ReadAs $account -Value $value -Link $script:Learn.AdoUser -Detail $detail -Action 'A project collection administrator adds or enables the user again.'
            } elseif ($state -in 'active', 'pending') {
                $extra = $levelName -match '(?i)stakeholder' ? ' Stakeholders can''t open private repositories and code.' : ''
                if ($state -eq 'pending') { $extra += ' The person was invited, but has not signed in yet.' }
                New-AccessLayer -Layer 'User' -System 'AzureDevOps' -Status 'ok' -ReadAs $account -Value $value -Detail "$detail$extra"
            } else { New-AccessLayer -Layer 'User' -System 'AzureDevOps' -Status 'no data' -ReadAs $account -Value $value -Detail $detail }
            $projects = $mine -is [System.Collections.IDictionary] ? $mine['projectEntitlements'] : $null
            if ($projects -isnot [array]) { New-UnreadLayer -Layer 'Project' -System 'AzureDevOps' -ReadAs $account -Because "Azure DevOps sent no list of projects for this user ($where)."; continue }
            $project = $projects | Where-Object { (Get-PropertyValue (Get-PropertyValue $_ 'projectRef') 'name' '') -eq $entry.Project } | Select-Object -First 1
            if ($project) {
                $group = Get-FieldText (Get-PropertyValue $project 'group') 'displayName'
                New-AccessLayer -Layer 'Project' -System 'AzureDevOps' -Status 'ok' -ReadAs $account -Value "${where}: $group" -Detail "Member of the project ${where}$($group ? " ($group)" : '')."
            } else {
                New-AccessLayer -Layer 'Project' -System 'AzureDevOps' -Status 'missing' -ReadAs $account -Link $script:Learn.AdoUser -Detail "The user isn't in the list of members of the project $where. A project collection administrator can open it without being in the list." `
                    -Action 'A project administrator adds the person to a team or group of the project.'
            }
        } catch {
            $status = Get-D365ErrorStatus -ErrorRecord $_
            $because = "${where}: $($_.Exception.Message)" + ($status -in 'access-denied', 'sign-in-required' ? ' Reading users of the organization needs a Project Collection Administrator.' : '')
            foreach ($name in 'User', 'Project') { New-UnreadLayer -Layer $name -System 'AzureDevOps' -Because $because -Reason $status }
        } finally { if ($connection) { Remove-AdoSession -Session $connection } }
    }
}

#endregion

#region The whole check

function Get-PersonLayer {
    # Every layer of one person, and the failed sign-ins.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [AllowNull()][pscustomobject]$Entry, [string]$TenantId, [Parameter(Mandatory)][pscustomobject]$Found,
        [Parameter(Mandatory)][string[]]$System, [object[]]$Group = @(), [string]$App, [switch]$NoSignIn
    )
    $person = $Found.Person
    $layers = [System.Collections.Generic.List[object]]::new()
    foreach ($item in @(Get-AccountLayer -Found $Found)) { $layers.Add($item) }
    $failures = @()
    if (-not $NoSignIn) {
        $signIn = Get-SignInResult -Config $Config -TenantId $TenantId -Person $person -System $System
        $failures = $signIn.Failures
        foreach ($item in $signIn.Layers) { $layers.Add($item) }
    }
    $adminRoles = @()
    if ($Entry) {
        foreach ($item in @(Get-LicenseLayer -Config $Config -TenantId $TenantId -Person $person -System $System)) { $layers.Add($item) }
        # The groups of the person are read only when a group matters. Business Central also lets administrators in.
        $membership = [pscustomobject]@{ AdminRoles = @() }
        if (@($Group | Where-Object { $_.State -eq 'group' -or $_.System -eq 'BusinessCentral' }).Count -gt 0) {
            $membership = Get-AccessMembership -Config $Config -TenantId $TenantId -Person $person
        }
        $adminRoles = $membership.AdminRoles
        foreach ($item in $Group) { $layers.Add((Get-GroupLayer -Config $Config -TenantId $TenantId -Person $person -Group $item -Membership $membership)) }
    }
    $product = @(
        if ($System -contains 'Dataverse') { Get-DataverseLayer -Config $Config -Entry $Entry -Person $person -App $App }
        if ($System -contains 'FinanceOperations') { Get-FoLayer -Config $Config -Entry $Entry -Person $person }
        if ($System -contains 'BusinessCentral') { Get-BcLayer -Config $Config -Entry $Entry -Person $person }
        if ($System -contains 'AzureDevOps') { Get-AdoLayer -Config $Config -Person $person }
    )
    foreach ($item in $product) { $layers.Add($item) }
    if ($Entry) { Set-LicenseWeight -Layer $layers.ToArray() -EnvironmentType $Entry.Type -AdminRoles $adminRoles }
    $sorted = @($layers | Sort-Object { $script:LayerOrder.IndexOf($_.Layer) }, System -Stable)
    return [pscustomobject]@{ Layers = $sorted; Failures = $failures }
}

function Compare-AccessLayer {
    <#
    .SYNOPSIS
        What one person has and the other doesn't, for each layer that has values. A layer that wasn't read is "not compared".
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][object[]]$First, [Parameter(Mandatory)][object[]]$Second)
    foreach ($group in @($First) + @($Second) | Where-Object Layer -NotIn 'Sign-in', 'Person link' | Group-Object { "$($_.System)|$($_.Layer)" }) {
        $system, $layer = $group.Name.Split('|')
        $one = @($First | Where-Object { $_.System -in $system, '' -and $_.Layer -eq $layer })
        $two = @($Second | Where-Object { $_.System -in $system, '' -and $_.Layer -eq $layer })
        if (@($First + $Second | Where-Object { $_.Layer -eq $layer -and $_.System -ne '' }).Count -gt 0 -and $system -eq '') { continue }
        $state = { param($List) $List.Count -gt 0 ? (@($List | ForEach-Object Status | Select-Object -Unique) -join ', ') : 'does not apply' }
        $unread = @($one + $two | Where-Object Status -In 'not read', 'no data').Count -gt 0
        $firstValues = @($one | ForEach-Object Value | Where-Object { $_ } | Select-Object -Unique)
        $secondValues = @($two | ForEach-Object Value | Where-Object { $_ } | Select-Object -Unique)
        $onlyFirst = @($firstValues | Where-Object { $_ -notin $secondValues })
        $onlySecond = @($secondValues | Where-Object { $_ -notin $firstValues })
        $isDifferent = $onlyFirst.Count + $onlySecond.Count -gt 0 -or (& $state $one) -ne (& $state $two)
        [pscustomobject]@{
            Kind = 'Difference'; Layer = $layer; System = $system
            Result = $unread ? 'not compared' : ($isDifferent ? 'different' : 'same') + (@($one + $two | Where-Object Partial).Count -gt 0 ? ' (one list is only a part)' : '')
            First = & $state $one; Second = & $state $two
            OnlyFirst = $unread ? '' : (Format-ValueList $onlyFirst 50); OnlySecond = $unread ? '' : (Format-ValueList $onlySecond 50)
        }
    }
}

function Resolve-AccessScope {
    # The environment and the products to check. Sends nothing.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [string]$Environment, [string[]]$System = @(), [switch]$AzureDevOps)
    $entry = $null
    $products = @()
    if ($Environment) {
        $entry = @($Config.Environments | Where-Object Name -EQ $Environment)
        if ($entry.Count -ne 1) {
            $names = @($Config.Environments | ForEach-Object { "$($_.Name) ($($_.Type))" }) -join ', '
            throw (New-D365Error -Status 'config-error' -Message "Environment '$Environment' isn't in $($Config.Path) exactly once. Available: $($names ? $names : 'none'). Nothing was sent.")
        }
        $entry = $entry[0]
        $products = @($script:SystemProperty.get_Keys() | Where-Object { $entry.($script:SystemProperty[$_]) })
        $absent = @($System | Where-Object { $_ -notin $products })
        if ($absent.Count -gt 0 -or $products.Count -eq 0) {
            throw (New-D365Error -Status 'not-configured' -Message "Environment '$($entry.Name)' has no address for $($absent.Count -gt 0 ? ($absent -join ', ') : 'any product') in $($Config.Path). Nothing was sent.")
        }
        if ($System.Count -gt 0) { $products = @($products | Where-Object { $_ -in $System }) }
    }
    # Azure DevOps is a question of its own, often in another tenant. So one of them never explains the other.
    if ([bool]$Environment -eq [bool]$AzureDevOps -or ($AzureDevOps -and $System.Count -gt 0)) {
        throw (New-D365Error -Status 'config-error' -Message 'Name either an environment or -AzureDevOps, not both. Nothing was sent.')
    }
    $tenantId = $entry ? $entry.TenantId : [string](@($Config.AzureDevOps | ForEach-Object TenantId) | Select-Object -First 1)
    return [pscustomobject]@{ Entry = $entry; Systems = $AzureDevOps ? @('AzureDevOps') : $products; TenantId = $tenantId }
}

function Get-D365UserAccess {
    <#
    .SYNOPSIS
        Checks what one person needs to open one environment, layer by layer, and names the first layer that is missing.
    .DESCRIPTION
        Status is ok when every layer was read, incomplete when a part wasn't, and otherwise the reason why nothing was
        checked, such as several-found or network-rule. Conclusions has one row for each product. With CompareWith, Differences shows what
        only one of the two people has.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Person, [string]$Environment, [string[]]$System = @(),
        [string]$App, [string]$CompareWith, [switch]$AzureDevOps
    )
    $result = [ordered]@{
        Environment = $Environment; Type = ''; Person = $Person; ComparedWith = $CompareWith; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''
        People = @(); Conclusions = @(); Layers = @(); Failures = @(); Differences = @()
    }
    try {
        $scope = Resolve-AccessScope -Config $Config -Environment $Environment -System $System -AzureDevOps:$AzureDevOps
        if ($App -and $scope.Systems -notcontains 'Dataverse') { throw (New-D365Error -Status 'config-error' -Message '-App works only for an app in Dataverse. Nothing was sent.') }
        if ($scope.Entry) { $result.Environment = $scope.Entry.Name; $result.Type = $scope.Entry.Type }
        $found = @(foreach ($text in @($Person) + @($CompareWith ? $CompareWith : @())) {
                $one = Find-AccessPerson -Config $Config -TenantId $scope.TenantId -Text $text
                if (-not $one.Person) {
                    $result.People = $one.People
                    throw (New-D365Error -Status $one.Status -Message "'$(Get-SafeText -Text $text -MaxLength 60)': $($one.Note)")
                }
                $one
            })
        $title = { param($Item) $Item.Person.Name ? "$($Item.Person.Name) ($($Item.Person.SignInName))" : $Item.Person.SignInName }
        $result.Person = & $title $found[0]
        if ($CompareWith) { $result.ComparedWith = & $title $found[1] }
        if ($found.Count -eq 2 -and $found[0].Person.SignInName -eq $found[1].Person.SignInName) { throw (New-D365Error -Status 'config-error' -Message 'Both names are the same account.') }
        $groups = @(foreach ($name in $scope.Systems | Where-Object { $_ -in 'Dataverse', 'BusinessCentral' }) { Get-EnvironmentGroup -Config $Config -Entry $scope.Entry -System $name })
        $shared = @{ Config = $Config; Entry = $scope.Entry; TenantId = $scope.TenantId; System = $scope.Systems; Group = $groups; App = $App }
        $first = Get-PersonLayer @shared -Found $found[0]
        $result.Layers = $first.Layers
        $result.Failures = $first.Failures
        $result.Conclusions = @(foreach ($name in $scope.Systems) { Get-AccessConclusion -Layer $first.Layers -System $name })
        $all = @($first.Layers)
        if ($CompareWith) {
            $second = Get-PersonLayer @shared -Found $found[1] -NoSignIn
            $result.Differences = @(Compare-AccessLayer -First $first.Layers -Second $second.Layers)
            $all += $second.Layers
        }
        $result.ReadAs = @($all | ForEach-Object ReadAs | Where-Object { $_ } | Select-Object -Unique) -join ', '
        $unread = @($all | Where-Object { $_.Needed -and ($_.Status -eq 'not read' -or $_.Partial) })
        if (@($all | Where-Object Status -NE 'not read').Count -eq 0) {
            # Nothing was read at all, for example because of the country or the sign-in. That reason is the status.
            $result.Status = $all[0].Reason
            $result.Note = "Nothing was read. $($all[0].Detail)"
        } elseif ($unread.Count -gt 0) {
            $result.Status = 'incomplete'
            $result.Note = "Not read, or only in part: $(@($unread | ForEach-Object { $_.System ? "$($_.Layer) in $($script:SystemTitle[$_.System])" : $_.Layer } | Select-Object -Unique) -join ', '). See the reason in each row."
        }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
    }
    return [pscustomobject]$result
}

function Get-D365AppAccess {
    <#
    .SYNOPSIS
        Who can open one model-driven app: its security roles, and for each role the enabled users and the teams that have it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][string]$Environment, [Parameter(Mandatory)][string]$App)
    $result = [ordered]@{
        Environment = $Environment; Type = ''; App = $App; ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''; Roles = @()
    }
    $connection = $null
    try {
        $connection = New-D365DataSession -Config $Config -Environment $Environment -System Dataverse
        $result.Environment = $connection.Environment
        $result.Type = $connection.Type
        $result.ReadAs = Get-ReaderText -Session $connection
        $found = Find-AccessApp -Session $connection -App $App
        $result.App = $found.Name
        $limit = 50
        $result.Roles = @(foreach ($role in $found.Roles) {
                $row = [ordered]@{ Kind = 'Role of the app'; Role = $role.Name; Status = 'ok'; Users = ''; Teams = ''; MoreUsers = 'no' }
                try {
                    $users = Get-ListAnswer -Answer (Invoke-D365UserRead -Session $connection -Read RoleUsers -Id $role.RootId) -What 'the users of a role'
                    $teams = Get-ListAnswer -Answer (Invoke-D365UserRead -Session $connection -Read RoleTeams -Id $role.RootId) -What 'the teams of a role'
                    $row.Users = @($users.Rows | Select-Object -First $limit | ForEach-Object { "$(Get-FieldText $_ 'fullname') <$(Get-FieldText $_ 'domainname')>" }) -join '; '
                    $row.Teams = @($teams.Rows | Select-Object -First $limit | ForEach-Object { Get-FieldText $_ 'name' }) -join '; '
                    $row.MoreUsers = $users.HasMore -or $users.Rows.Count -gt $limit ? 'yes' : 'no'
                } catch {
                    $row.Status = Get-D365ErrorStatus -ErrorRecord $_
                    $row.Users = "not read: $(ConvertTo-OneLine -Text $_.Exception.Message)"
                    $row.Teams = 'not read'
                    $row.MoreUsers = 'not read'
                    $result.Status = 'incomplete'
                }
                [pscustomobject]$row
            })
        $result.Note = ($found.Roles.Count -eq 0 ? 'The app has no security role. ' : '') +
        "Users are enabled users with the role directly. Members of the teams have it too, and aren't listed. $($script:EveryAppRole -join ', ') open every app. A person also needs an account, a license and the group of the environment."
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = $_.Exception.Message
    } finally { if ($connection) { Remove-D365DataSession -Session $connection } }
    return [pscustomobject]$result
}

#endregion

Export-ModuleMember -Function 'Get-AccessConclusion', 'New-AccessLayer', 'Get-D365UserAccess', 'Get-D365AppAccess', 'Read-AccessRow', 'Read-UserRow'
