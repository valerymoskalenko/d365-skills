#Requires -Version 7.4
<#
    PowerPlatform - reads the customer's Power Platform environments for the environments skill. Read-only.

    All requests go through Invoke-D365TenantRead in D365Skills.psm1, which has the fixed addresses and the token.
    This module checks whether the account can see every environment, and marks two things: unmanaged developer
    environments, which Microsoft suspends, and a type that differs from d365-project.json (not for the tenant's
    default environment, whose type is Default). Import D365Skills.psm1 first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Directory roles that see every environment in the admin list.
# https://learn.microsoft.com/power-platform/admin/use-service-admin-role-manage-tenant
$script:AdminRoles = @{
    '62e90394-69f5-4237-9190-012177145e10' = 'Global Administrator'
    '11648597-926c-4cf3-9c36-bcebb0ba8dcc' = 'Power Platform Administrator'
    '44367163-eba1-44c3-98af-f5787879f96a' = 'Dynamics 365 Administrator'
}

# https://learn.microsoft.com/power-platform/important-changes-coming#deprecation-of-unmanaged-developer-environments-and-the-power-apps-developer-plan
$script:UnmanagedDeveloperText = 'Unmanaged developer environment: Microsoft suspends these from 2026-12-15 and deletes them ' +
'from 2027-01-15. To keep it, an administrator makes it a managed environment, or its solutions are moved, before 2026-12-15.'

function Get-D365EnvironmentList {
    <#
    .SYNOPSIS
        Lists the tenant's Power Platform environments, with the account in access.environmentAdmin. Never signs in.
    .DESCRIPTION
        First reads the account's directory roles from Microsoft Graph: only an administrator sees every environment.
        Then reads the admin list of environments. A problem with the list is a status with no environments, never an
        empty list. Without an administrator role, or if the roles can't be read, the status is "incomplete".
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config)
    $result = [ordered]@{
        ReadAs = ''; ReadAt = [DateTimeOffset]::Now; Status = 'ok'; Note = ''; Roles = 'not read'
        Environments = @(); UnmanagedDeveloper = 'not read'; TypeDifferences = 'not read'
    }
    $notes = [System.Collections.Generic.List[string]]::new()
    try {
        $isAdmin = $false
        try {
            $roles = Invoke-D365TenantRead -Config $Config -Read DirectoryRoles
            $result.ReadAs = $roles.ReadAs
            $names = @($roles.Items | ForEach-Object { $script:AdminRoles[[string](Get-Node $_ @('roleTemplateId'))] } |
                    Where-Object { $_ } | Sort-Object -Unique)
            $isAdmin = $names.Count -gt 0
            $result.Roles = $isAdmin ? ($names -join ', ') : 'none of Global, Power Platform or Dynamics 365 Administrator'
            if (-not $roles.Complete) { $notes.Add($roles.Note) }
        } catch {
            $status = Get-D365ErrorStatus -ErrorRecord $_
            # Without an account or a sign-in, the list can't be read either.
            if ($status -in 'not-configured', 'config-error', 'network-rule', 'wrong-identity') { throw }
            $notes.Add("The roles of the account were not read: $($_.Exception.Message)")
        }
        if (-not $isAdmin) {
            $notes.Add('Without an active Global, Power Platform or Dynamics 365 Administrator role, the list has only some environments. A role that is only eligible in Privileged Identity Management must be activated first.')
        }

        $list = Invoke-D365TenantRead -Config $Config -Read Environments
        $result.ReadAs = $list.ReadAs
        if (-not $list.Complete) { $notes.Add($list.Note) }
        $configured = @($Config.Environments)
        $environments = @(foreach ($item in $list.Items) {
                $id = [string](Get-Node $item @('name'))
                $properties = Get-Node $item @('properties')
                $sku = [string](Get-Node $properties @('environmentSku'))
                $protection = [string](Get-Node $properties @('governanceConfiguration', 'protectionLevel'))
                $dataverseHost = Get-UrlHost -Url ([string](Get-Node $properties @('linkedEnvironmentMetadata', 'instanceUrl')))
                $foHost = Get-UrlHost -Url ([string](Get-Node $properties @('finOpsMetadata', 'url')))
                # Protection level: Standard is a managed environment, Basic isn't.
                # https://learn.microsoft.com/power-platform/admin/managed-environment-enable
                $managed = switch -CaseSensitive ($protection) {
                    'Standard' { 'yes' }
                    'Basic' { 'no' }
                    '' { 'unknown' }
                    default { "unknown ($(ConvertTo-OneLine -Text $protection))" }
                }
                $match = @($configured | Where-Object {
                        ($id -and $_.EnvironmentId -eq $id) -or
                        ($dataverseHost -and (Get-UrlHost -Url $_.DataverseUrl) -eq $dataverseHost) -or
                        ($foHost -and (Get-UrlHost -Url $_.FoUrl) -eq $foHost) }) | Select-Object -First 1
                $findings = [System.Collections.Generic.List[string]]::new()
                if ($sku -ceq 'Developer') {
                    if ($managed -eq 'no') { $findings.Add($script:UnmanagedDeveloperText) }
                    elseif ($managed -ne 'yes') {
                        $findings.Add('Developer environment whose managed state is unknown: check it in the Power Platform admin center before 2026-12-15.')
                    }
                }
                # The default environment of a tenant has its own type, Default: it is neither a production nor a
                # sandbox environment, and customers use it both ways. So its type isn't compared.
                # https://learn.microsoft.com/power-platform/admin/environments-overview#environment-types
                if ($match -and $sku -and $sku -cne 'Default') {
                    $isProduction = $sku -ceq 'Production'
                    if (($match.Type -eq 'production') -ne $isProduction) {
                        $findings.Add("d365-project.json says $($match.Type), and the Power Platform says $(ConvertTo-OneLine -Text $sku).")
                    }
                }
                [pscustomobject]@{
                    Name       = ConvertTo-OneLine -Text ([string](Get-Node $properties @('displayName')))
                    ConfigName = $match ? $match.Name : ''
                    Type       = ConvertTo-OneLine -Text $sku
                    Managed    = $managed
                    State      = ConvertTo-OneLine -Text ([string](Get-Node $properties @('states', 'management', 'id')))
                    Created    = "$((ConvertTo-UtcDate -Value (Get-Node $properties @('createdTime')))?.ToString('yyyy-MM-dd'))"
                    CreatedBy  = ConvertTo-OneLine -Text ([string](Get-Node $properties @('createdBy', 'displayName')))
                    Dataverse  = $dataverseHost
                    Id         = ConvertTo-OneLine -Text $id
                    Finding    = $findings -join ' '
                }
            })
        $result.Environments = $environments
        $result.UnmanagedDeveloper = @($environments | Where-Object { $_.Finding -like 'Unmanaged developer*' }).Count
        $result.TypeDifferences = @($environments | Where-Object { $_.Finding -like '*d365-project.json says*' }).Count
        if ($notes.Count -gt 0) { $result.Status = 'incomplete' }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $notes.Add($_.Exception.Message)
        $result.Environments = @()
        $result.UnmanagedDeveloper = 'not read'
        $result.TypeDifferences = 'not read'
    }
    $result.Note = $notes -join ' '
    return [pscustomobject]$result
}

Export-ModuleMember -Function 'Get-D365EnvironmentList'
