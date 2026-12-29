#Requires -Version 7.4
<#
    BapTools - runs a few commands of the open source module d365bap.tools with the sign-in of the project:
    https://github.com/d365collaborative/d365bap.tools (MIT). The maintainer chose it for new environments on 2026-12-29.
    Import D365Skills first.

    The module doesn't ask in which tenant it works: it takes the sign-in that is active. So this file never loads it
    into the script's own process. It starts a new PowerShell process that has
    - the Azure CLI profile of the project (AZURE_CONFIG_DIR = ~/.azure-<azProfile>), and the module's sign-in type AzCli,
      set for this process only;
    - no Az PowerShell sign-in, so that the module can't use it by mistake;
    - its own folder for the lists that the module saves (APPDATA), one for each account and tenant.
    In that process, the token that the module itself uses is read, and its tenant and account must be those of the
    project. Only then a command runs. So nothing changes in the user's own sign-ins, and a wrong tenant stops everything.

    Only the commands in $script:HostCommands can run, with the parameters that are written there. The one that changes
    something is Create: New-UnifiedEnvironmentV2. EnvironmentCreate.psm1 calls it, after the user's yes.

    The plugin never installs the module, and it accepts only the version that was read and tested.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ToolName = 'd365bap.tools'
$script:ToolVersion = '0.5.45'
$script:ToolPowerShell = [version]'7.6'      # from the module's own manifest
$script:HostCommands = 'SignIn', 'Environments', 'Locations', 'Preview', 'Create'
$script:TokenResources = 'https://api.powerplatform.com', 'https://service.powerapps.com/'

#region In the script's own process

function Get-BapToolsProblem {
    <#
    .SYNOPSIS
        Why d365bap.tools can't be used on this computer, or empty text. Loads nothing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if ($PSVersionTable.PSVersion -lt $script:ToolPowerShell) {
        return "$($script:ToolName) needs PowerShell $($script:ToolPowerShell) or later, and this is $($PSVersionTable.PSVersion)."
    }
    $versions = @(Get-Module -ListAvailable -Name $script:ToolName | ForEach-Object { [string]$_.Version } | Sort-Object -Unique)
    if ($script:ToolVersion -in $versions) { return '' }
    return "$($script:ToolName) $($script:ToolVersion) isn't installed$($versions.Count ? ", only $($versions -join ', ')" : ''). The plugin uses only the version that was tested with it."
}

function Assert-BapTool {
    <#
    .SYNOPSIS
        Stops unless the tested version of d365bap.tools is on this computer.
    #>
    [CmdletBinding()]
    param()
    $problem = Get-BapToolsProblem
    if ($problem) {
        throw (New-D365Error -Status 'not-installed' -Message "$problem ""Install the tools"" in the connect skill has the steps. Nothing was sent.")
    }
}

function Get-BapToolsFolder {
    # Tests replace it.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return Get-D365DataFolder -Name 'bap-tools'
}

function Get-BapRunFolder {
    <#
    .SYNOPSIS
        The folder of one run: request.json, result.json and log.txt. The files have names of environments, no tokens.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{32,64}\z')][string]$Id)
    return Join-Path (Get-BapToolsFolder) 'runs' $Id
}

function Start-BapHostProcess {
    # Starts the new PowerShell process, hidden and without a connection to this one. Tests mock it.
    # With -TimeoutSeconds it waits, and ends the process when the time is over.
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$RunFolder, [Parameter(Mandatory)][hashtable]$Environment, [int]$TimeoutSeconds)
    $quote = { param([string]$Text) "'" + $Text.Replace("'", "''") + "'" }
    $modules = @('D365Skills', 'BapTools' | ForEach-Object { & $quote (Join-Path $PSScriptRoot "$_.psm1") }) -join ', '
    # All output goes to the log: nobody reads the streams of this process.
    $command = "& { Import-Module -Name $modules; Invoke-BapToolsHost -RunFolder $(& $quote $RunFolder) } *> $(& $quote (Join-Path $RunFolder 'log.txt'))"
    $arguments = @('-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command)))
    $program = Join-Path $PSHOME ((Get-D365Platform) -eq 'Windows' ? 'pwsh.exe' : 'pwsh')
    $previous = @{}
    try {
        foreach ($key in $Environment.Keys) {
            $previous[$key] = [Environment]::GetEnvironmentVariable($key, 'Process')
            [Environment]::SetEnvironmentVariable($key, $Environment[$key], 'Process')
        }
        if ((Get-D365Platform) -eq 'Windows') {
            $process = Start-Process -FilePath $program -ArgumentList $arguments -WindowStyle Hidden -PassThru
        } elseif ($TimeoutSeconds) {
            $process = Start-Process -FilePath $program -ArgumentList $arguments -PassThru
        } else {
            # nohup and closed streams: the process must live on when Claude's command ends. Not tested on macOS.
            $null = Start-Process -FilePath '/bin/sh' -Wait -ArgumentList '-c', "'nohup ""$program"" $($arguments -join ' ') >/dev/null 2>&1 </dev/null &'"
            return $true
        }
    } finally {
        foreach ($key in $previous.Keys) { [Environment]::SetEnvironmentVariable($key, $previous[$key] ?? [NullString]::Value, 'Process') }
    }
    if (-not $TimeoutSeconds) { return $true }
    if ($process.WaitForExit($TimeoutSeconds * 1000)) { return $true }
    try { $process.Kill($true) } catch { Write-Verbose "The process had ended: $($_.Exception.Message)" }
    return $false
}

function Read-BapRunResult {
    <#
    .SYNOPSIS
        What a run wrote last: Stage, Sent, Status, Message, Data, and Worker (running, ended or stopped).
    .DESCRIPTION
        Worker is stopped when the process is gone before its last stage, for example after the computer was switched off.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][string]$RunFolder)
    $result = [ordered]@{ Stage = 'none'; Sent = $false; Status = ''; Message = ''; Data = @(); UpdatedUtc = ''; Worker = 'not started' }
    $path = Join-Path $RunFolder 'result.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return [pscustomobject]$result }
    $answer = ConvertFrom-JsonText -Json ([IO.File]::ReadAllText($path))
    $result.Stage = [string]$answer['stage']; $result.Sent = $answer['sent'] -eq $true; $result.Status = [string]$answer['status']
    $result.Message = Get-MaskedText -Value ([string]$answer['message']) -MaxLength 600
    $result.Data = @($answer['data']); $result.UpdatedUtc = [string]$answer['updatedUtc']
    if ($result.Stage -in 'finished', 'failed') { $result.Worker = 'ended' }
    else {
        # The start time too: after a restart, another program can have the same number.
        $process = Get-Process -Id ([int]$answer['processId']) -ErrorAction Ignore
        $isSame = $process -and $process.StartTime.ToUniversalTime().ToString('yyyyMMddHHmmss') -eq [string]$answer['processStart']
        $result.Worker = $isSame ? 'running' : 'stopped'
    }
    return [pscustomobject]$result
}

function Start-BapToolsRun {
    <#
    .SYNOPSIS
        Starts one command of the fixed list in its own process, with the sign-in of the project. Returns the run folder.
    .PARAMETER TimeoutSeconds
        Waits for the end. Without it, the process goes on alone, and Read-BapRunResult shows where it is.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][pscustomobject]$SignIn,
        [Parameter(Mandatory)][ValidateSet('SignIn', 'Environments', 'Locations', 'Preview', 'Create')][string]$Command,
        [System.Collections.IDictionary]$Value = @{},
        [string]$Id = [guid]::NewGuid().ToString('N'),
        [int]$TimeoutSeconds
    )
    Assert-BapTool
    $null = Assert-D365Network -SignIn $SignIn
    $azure = Get-D365AzCliSetting -SignIn $SignIn
    $folder = Get-BapRunFolder -Id $Id
    if (Test-Path -LiteralPath $folder) { throw (New-D365Error -Status 'draft-error' -Message 'This run was started before. Nothing was sent.') }
    # One folder for the module's own lists for each account and tenant, so that it never shows those of another customer.
    $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$($SignIn.TenantId)|$($SignIn.Account)|$($SignIn.AzProfile)".ToLowerInvariant())))
    $lists = Join-Path (Get-BapToolsFolder) 'lists' $key.Substring(0, 16).ToLowerInvariant()
    $null = New-Item -ItemType Directory -Path $folder, $lists -Force
    $request = [ordered]@{ command = $Command; tenantId = $SignIn.TenantId; account = $SignIn.Account; alias = $SignIn.Alias; value = $Value }
    [IO.File]::WriteAllText((Join-Path $folder 'request.json'), ($request | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    $environment = @{
        AZURE_CONFIG_DIR = $azure.ConfigDirectory; APPDATA = $lists; D365_SKILLS_USAGE = 'off'
        PATH = $azure.ProgramFolder + [IO.Path]::PathSeparator + $env:PATH
    }
    $ended = Start-BapHostProcess -RunFolder $folder -Environment $environment -TimeoutSeconds $TimeoutSeconds
    if ($TimeoutSeconds -and -not $ended) {
        throw (New-D365Error -Status 'failed' -Message "$($script:ToolName) didn't finish in $TimeoutSeconds seconds, and was stopped. It only read.")
    }
    return $folder
}

function Invoke-BapToolsRead {
    <#
    .SYNOPSIS
        Runs one reading command of d365bap.tools, and returns its rows. A problem is an error with its status.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][pscustomobject]$SignIn,
        [Parameter(Mandatory)][ValidateSet('SignIn', 'Environments', 'Locations', 'Preview')][string]$Command,
        [System.Collections.IDictionary]$Value = @{},
        [int]$TimeoutSeconds = 240
    )
    $folder = Start-BapToolsRun -SignIn $SignIn -Command $Command -Value $Value -TimeoutSeconds $TimeoutSeconds
    $result = Read-BapRunResult -RunFolder $folder
    # The files have names and addresses of the customer. They stay only if nothing else says what went wrong.
    if ($result.Stage -eq 'finished' -or $result.Message) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction Ignore }
    if ($result.Stage -ne 'finished') {
        $message = $result.Message ? $result.Message : "The process of $($script:ToolName) ended without a result. Its log: $(Join-Path $folder 'log.txt')."
        throw (New-D365Error -Status ($result.Status ? $result.Status : 'failed') -Message "$message Nothing was created.")
    }
    return $result.Data
}

function Get-D365BapInformation {
    <#
    .SYNOPSIS
        What d365bap.tools sees with the sign-in of the project: SignIn (account and tenant), Environments or Locations.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][pscustomobject]$Config, [Parameter(Mandatory)][ValidateSet('SignIn', 'Environments', 'Locations')][string]$Show)
    $result = [ordered]@{ Status = 'ok'; Note = ''; ReadAs = ''; TenantId = ''; Rows = @() }
    try {
        $signIn = Resolve-D365SignIn -Config $Config -Purpose 'environmentAdmin'
        $result.ReadAs = "$($signIn.Alias) ($($signIn.Account))"
        $result.TenantId = $signIn.TenantId
        $rows = @(Invoke-BapToolsRead -SignIn $signIn -Command $Show)
        $result.Rows = @(foreach ($row in $rows) {
                $clean = [ordered]@{}
                foreach ($name in $row.get_Keys()) { $clean[$name] = $row[$name] -is [string] ? (Get-SafeText -Text $row[$name] -MaxLength 200) : $row[$name] }
                [pscustomobject]$clean
            })
        $result.Note = switch ($Show) {
            'SignIn' { 'The token that d365bap.tools uses is for this account and this tenant. Your own Azure PowerShell and Azure CLI sign-ins were not used or changed.' }
            'Environments' { 'An account that isn''t an administrator sees only some environments.' }
            default { 'The locations of the service, not of this tenant: New-D365Environment.ps1 checks if the tenant must use a macro region.' }
        }
    } catch {
        $result.Status = Get-D365ErrorStatus -ErrorRecord $_
        $result.Note = ConvertTo-OneLine -Text $_.Exception.Message
    }
    return [pscustomobject]$result
}

#endregion

#region In the new process

function Write-BapStage {
    # Replaces the file in one step, so that a reader never sees half of it.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RunFolder, [Parameter(Mandatory)][string]$Stage, [bool]$Sent, [string]$Status, [string]$Message, [object[]]$Data = @())
    $process = Get-Process -Id $PID
    $content = [ordered]@{
        stage = $Stage; sent = $Sent; status = $Status; message = $Message; updatedUtc = [datetime]::UtcNow.ToString('yyyy-MM-dd HH:mm')
        processId = $PID; processStart = $process.StartTime.ToUniversalTime().ToString('yyyyMMddHHmmss'); data = $Data
    }
    $path = Join-Path $RunFolder 'result.json'
    [IO.File]::WriteAllText("$path.new", ($content | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    [IO.File]::Move("$path.new", $path, $true)
}

function Import-BapTool {
    # Loads the module for this process: sign-in type AzCli, and no Az PowerShell sign-in. Tests mock it.
    [CmdletBinding()]
    param()
    $run = { param([string]$Name, [hashtable]$Options = @{}) & (Get-Command -Name $Name -ErrorAction Stop) @Options }
    Import-Module -Name 'Az.Accounts' -ErrorAction Stop
    $null = & $run 'Disable-AzContextAutosave' @{ Scope = 'Process' }
    $null = & $run 'Clear-AzContext' @{ Scope = 'Process'; Force = $true }
    Import-Module -Name 'PSFramework' -ErrorAction Stop
    # Not Set-BapToolsAuthProvider: that saves the choice for all sessions of the user.
    & $run 'Set-PSFConfig' @{ FullName = 'd365bap.tools.auth.provider'; Value = 'AzCli' }
    Import-Module -Name $script:ToolName -RequiredVersion $script:ToolVersion -ErrorAction Stop
    if ((& $run 'Get-BapToolsAuthProvider') -cne 'AzCli') { throw "$($script:ToolName) didn't take the Azure CLI as its sign-in." }
}

function Get-BapToolToken {
    # The token that the module itself gets for a service, from its own function. Tests mock it.
    [CmdletBinding()]
    [OutputType([securestring])]
    param([Parameter(Mandatory)][string]$Resource)
    $function = & (Get-Module -Name $script:ToolName) { param([string]$Name) Get-Command -Name $Name } 'Get-BapAccessToken'
    return & $function -ResourceUrl $Resource
}

function Invoke-BapToolCommand {
    # One command of the module. The callers name only the commands below. Tests mock it.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Get-BapEnvironment', 'Get-PpacDeployLocation', 'New-UnifiedEnvironmentV2')][string]$Name,
        [hashtable]$Options = @{}
    )
    & (Get-Command -Name $Name -Module $script:ToolName -ErrorAction Stop) @Options
}

function Get-BapToolError {
    # The last error text of the module: many of its commands only write a message and return nothing. Tests mock it.
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $last = & (Get-Command -Name 'Get-PSFMessage' -ErrorAction Stop) -Errors | Select-Object -Last 1
    $text = [string](Get-PropertyValue $last 'Message' '')
    return $text -replace '<[^>]{1,40}>', ''
}

function Get-BapNameMatch {
    # The environments that the module would find under this name: it compares the ID, the name and the Lifecycle Services ID.
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Environment, [Parameter(Mandatory)][string]$Name)
    return @($Environment | Where-Object { $Name -in [string]$_.PpacEnvId, [string]$_.PpacEnvName, [string](Get-PropertyValue $_ 'LinkedAppLcsEnvId' '') })
}

function Invoke-BapToolsHost {
    <#
    .SYNOPSIS
        Runs in the new process: loads d365bap.tools, checks its token, and runs the one command of request.json.
    .DESCRIPTION
        Every step is written to result.json. "sent" becomes true just before the command that creates something, so an
        error before it always means that nothing was created.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RunFolder)
    $sent = $false
    try {
        Write-BapStage -RunFolder $RunFolder -Stage 'starting'
        $request = ConvertFrom-JsonText -Json ([IO.File]::ReadAllText((Join-Path $RunFolder 'request.json')))
        $command = [string]$request['command']
        if ($command -cnotin $script:HostCommands) { throw 'Unknown command.' }
        $value = $request['value']
        Import-BapTool
        Write-BapStage -RunFolder $RunFolder -Stage 'checking'
        foreach ($resource in $script:TokenResources) {
            Assert-D365TokenIdentity -Token (Get-BapToolToken -Resource $resource) -TenantId $request['tenantId'] -Account $request['account'] -Alias $request['alias']
        }
        $data = switch ($command) {
            'SignIn' { [ordered]@{ Account = $request['account']; TenantId = $request['tenantId']; Tool = $script:ToolName; Version = $script:ToolVersion } }
            'Environments' {
                foreach ($item in Invoke-BapToolCommand -Name 'Get-BapEnvironment') {
                    [ordered]@{
                        Name = [string]$item.PpacEnvName; Type = [string]$item.PpacEnvSku; Kind = [string]$item.EnvType; State = [string]$item.State; Location = [string]$item.PpacRegion
                        AzureRegion = [string]$item.AzureRegion; Dataverse = [string]$item.PpacEnvUri; Fno = [string]$item.FinOpsEnvUri; Id = [string]$item.PpacEnvId; TenantId = [string]$item.TenantId
                    }
                }
            }
            'Locations' {
                foreach ($item in Invoke-BapToolCommand -Name 'Get-PpacDeployLocation') {
                    [ordered]@{ Location = [string]$item.Id; Name = [string]$item.Name; AzureRegions = [string]$item.AzureRegionsList; Disabled = [bool]$item.IsDisabled }
                }
            }
            default {
                $options = @{
                    Type = [string]$value['kind']; Name = [string]$value['name']; CustomDomainName = [string]$value['domain']; Location = [string]$value['location']
                    Template = [string]$value['template']; NoDemoDb = -not $value['demoData']
                }
                foreach ($pair in @('language', 'Language'), @('currency', 'Currency'), @('version', 'Version'), @('securityGroupId', 'SecurityGroup')) {
                    if ($value[$pair[0]]) { $options[$pair[1]] = [string]$value[$pair[0]] }
                }
                if ($command -ceq 'Preview') {
                    $plan = Invoke-BapToolCommand -Name 'New-UnifiedEnvironmentV2' -Options ($options + @{ WhatIf = $true }) | Select-Object -Last 1
                    if (-not $plan) { throw "$($script:ToolName) gave no preview. $(Get-BapToolError)" }
                    [ordered]@{ Template = [string]$plan.Template; Location = [string]$plan.Location; Language = [string]$plan.BaseLanguage; LanguageName = [string]$plan.LanguageName; Currency = [string]$plan.CurrencyCode }
                } else {
                    # The module looks for the name first. If it finds one, it creates nothing and installs F&O there.
                    $all = @(Invoke-BapToolCommand -Name 'Get-BapEnvironment')
                    if ($all.Count -eq 0) { throw (New-D365Error -Status 'failed' -Message 'The list of environments is empty, so nobody knows if the name is free.') }
                    if (@($all | Where-Object { [string]$_.TenantId -ne $request['tenantId'] }).Count -gt 0) {
                        throw (New-D365Error -Status 'wrong-identity' -Message 'The list has environments of another tenant.')
                    }
                    $same = @(Get-BapNameMatch -Environment $all -Name $options.Name)
                    $expected = [string]$value['environmentId']
                    if (-not $expected -and $same.Count -gt 0) { throw (New-D365Error -Status 'duplicate' -Message "An environment with the name '$($options.Name)' exists already.") }
                    if ($expected -and ($same.Count -ne 1 -or [string]$same[0].PpacEnvId -ne $expected)) {
                        throw (New-D365Error -Status 'state-changed' -Message "The name '$($options.Name)' doesn't lead to exactly the environment $expected.")
                    }
                    $sent = $true
                    Write-BapStage -RunFolder $RunFolder -Stage 'creating' -Sent $true
                    $app = Invoke-BapToolCommand -Name 'New-UnifiedEnvironmentV2' -Options ($options + @{ ReadyStateTimeoutMinutes = 480; Confirm = $false; Verbose = $true }) | Select-Object -Last 1
                    if (-not $app) { throw "$($script:ToolName) stopped before F&O was installed. $(Get-BapToolError)" }
                    [ordered]@{ App = [string](Get-PropertyValue $app 'PpacD365AppName' ''); State = [string](Get-PropertyValue $app 'Status' '') }
                }
            }
        }
        Write-BapStage -RunFolder $RunFolder -Stage 'finished' -Sent $sent -Data @($data)
    } catch {
        Write-BapStage -RunFolder $RunFolder -Stage 'failed' -Sent $sent -Status (Get-D365ErrorStatus -ErrorRecord $_) -Message (Get-MaskedText -Value (ConvertTo-OneLine -Text $_.Exception.Message) -MaxLength 600)
    } finally {
        # The module starts jobs that read lists in the background. They would keep this process alive.
        Get-Job | Remove-Job -Force -ErrorAction Ignore
    }
}

#endregion

Export-ModuleMember -Function 'Assert-BapTool', 'Get-BapRunFolder', 'Get-BapToolsProblem', 'Get-D365BapInformation', 'Invoke-BapToolsHost', 'Invoke-BapToolsRead', 'Read-BapRunResult', 'Start-BapToolsRun'
