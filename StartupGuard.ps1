param(
    [ValidateSet('Enforce', 'DryRun', 'Restore', 'InstallTasks', 'UninstallTasks', 'Status', 'ScanJson')]
    [string]$Mode = 'Enforce',

    [ValidateSet('All', 'Machine', 'User')]
    [string]$Scope = 'All',

    [string]$BackupPath = '',
    [switch]$IncludeSystemTasks,
    [switch]$Silent
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'StartupCore.ps1')

function Write-GuardLog {
    param(
        [Parameter(Mandatory = $true)][string]$Level,
        [Parameter(Mandatory = $true)][string]$Message
    )

    try {
        Write-SGLog -Level $Level -Message $Message
    }
    catch {
        try {
            Write-SGLog "$Level" "$Message"
        }
        catch {
            # Logging must not prevent the guard from completing its work.
        }
    }
}

function Get-GuardPropertyValue {
    param(
        [Parameter(Mandatory = $false)]$InputObject,
        [Parameter(Mandatory = $true)][string[]]$Names
    )

    if ($null -eq $InputObject) {
        return $null
    }

    foreach ($name in $Names) {
        if ($InputObject -is [System.Collections.IDictionary]) {
            if ($InputObject.Contains($name)) {
                return $InputObject[$name]
            }
            continue
        }
        $property = $InputObject.PSObject.Properties[$name]
        if ($null -ne $property) {
            return $property.Value
        }
    }

    return $null
}

function Get-GuardWhitelistPath {
    $paths = Get-SGPaths
    $path = Get-GuardPropertyValue -InputObject $paths -Names @(
        'WhitelistPath',
        'WhitelistFile',
        'WhitelistJsonPath',
        'Whitelist'
    )

    if ($path -is [string] -and -not [string]::IsNullOrWhiteSpace($path)) {
        return $path
    }

    foreach ($property in $paths.PSObject.Properties) {
        if ($property.Name -match 'Whitelist' -and
            $property.Value -is [string] -and
            -not [string]::IsNullOrWhiteSpace($property.Value)) {
            return $property.Value
        }
    }

    return (Join-Path $PSScriptRoot 'whitelist.json')
}

function Get-GuardInitialSnapshotPath {
    $paths = Get-SGPaths
    $path = Get-GuardPropertyValue -InputObject $paths -Names @(
        'InitialSnapshotPath',
        'InitialBackupPath',
        'InitialSnapshot',
        'InitialBackup'
    )

    if ($path -is [string] -and -not [string]::IsNullOrWhiteSpace($path)) {
        return $path
    }

    foreach ($property in $paths.PSObject.Properties) {
        if ($property.Name -match 'Initial' -and
            $property.Name -match 'Snapshot|Backup' -and
            $property.Value -is [string] -and
            -not [string]::IsNullOrWhiteSpace($property.Value)) {
            return $property.Value
        }
    }

    return (Join-Path $PSScriptRoot 'initial_snapshot.json')
}

function Get-GuardAllowedIds {
    param([Parameter(Mandatory = $false)]$Whitelist)

    $ids = Get-GuardPropertyValue -InputObject $Whitelist -Names @(
        'AllowedIds',
        'AllowedItemIds',
        'Ids'
    )

    if ($null -eq $ids -and $Whitelist -is [System.Collections.IEnumerable] -and
        $Whitelist -isnot [string] -and $Whitelist -isnot [System.Collections.IDictionary]) {
        $ids = $Whitelist
    }

    $result = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    if ($null -eq $ids) {
        return ,$result
    }

    foreach ($entry in $ids) {
        if ($entry -is [string]) {
            if (-not [string]::IsNullOrWhiteSpace($entry)) {
                [void]$result.Add($entry)
            }
        }
        else {
            $id = Get-GuardPropertyValue -InputObject $entry -Names @('Id', 'ItemId', 'StartupId')
            if ($null -ne $id -and -not [string]::IsNullOrWhiteSpace([string]$id)) {
                [void]$result.Add([string]$id)
            }
        }
    }

    return ,$result
}

function Get-GuardItemId {
    param([Parameter(Mandatory = $true)]$Item)

    $id = Get-GuardPropertyValue -InputObject $Item -Names @('Id', 'ItemId', 'StartupId')
    if ($null -ne $id) {
        return [string]$id
    }

    return [string]$Item
}

function Get-GuardItemScope {
    param([Parameter(Mandatory = $true)]$Item)

    $itemScope = Get-GuardPropertyValue -InputObject $Item -Names @('Scope')
    if ($null -ne $itemScope) {
        return [string]$itemScope
    }

    return ''
}

function Get-GuardItems {
    param([switch]$IncludeSystemTasks)

    if ($IncludeSystemTasks) {
        return @(Get-SGAllStartupItems -IncludeSystemTasks)
    }

    return @(Get-SGAllStartupItems)
}

function Get-GuardEnforcementPlan {
    param(
        [Parameter(Mandatory = $true)][string]$RequestedScope,
        [Parameter(Mandatory = $true)][bool]$IsDryRun
    )

    $whitelistPath = Get-GuardWhitelistPath
    if (-not (Test-Path -LiteralPath $whitelistPath -PathType Leaf)) {
        Write-GuardLog -Level 'WARN' -Message '未检测到已保存的白名单，跳过自动拦截'
        return [pscustomobject]@{
            SafeExit            = $true
            Scope               = $RequestedScope
            DryRun              = $IsDryRun
            WouldDisable        = @()
            Allowed             = @()
            ProtectedSkipped    = @()
            AlreadyDisabled     = @()
            SkippedAdmin        = @()
            SkippedAdminCount   = 0
            Disabled            = @()
        }
    }

    $whitelist = Get-SGWhitelist
    $settings = Get-SGSettings
    $allowedIds = Get-GuardAllowedIds -Whitelist $whitelist
    $items = Get-GuardItems

    $isAdmin = [bool](Test-SGAdmin)
    $wouldDisable = New-Object System.Collections.ArrayList
    $allowedItems = New-Object System.Collections.ArrayList
    $protectedSkipped = New-Object System.Collections.ArrayList
    $alreadyDisabled = New-Object System.Collections.ArrayList
    $skippedAdmin = New-Object System.Collections.ArrayList
    $disabled = New-Object System.Collections.ArrayList
    $protectSystemItems = [bool](Get-GuardPropertyValue -InputObject $settings -Names @('ProtectSystemItems'))

    foreach ($item in $items) {
        $itemScope = Get-GuardItemScope -Item $item
        if ($RequestedScope -eq 'Machine' -and $itemScope -ne 'Machine') {
            continue
        }
        if ($RequestedScope -eq 'User' -and $itemScope -ne 'User') {
            continue
        }

        if (-not $isAdmin -and $RequestedScope -eq 'All' -and
            [bool](Get-GuardPropertyValue -InputObject $item -Names @('RequiresAdmin'))) {
            [void]$skippedAdmin.Add($item)
            continue
        }

        $itemId = Get-GuardItemId -Item $item
        if ($allowedIds.Contains($itemId)) {
            [void]$allowedItems.Add($item)
            continue
        }

        $enabled = [bool](Get-GuardPropertyValue -InputObject $item -Names @('IsEnabled'))
        if (-not $enabled) {
            [void]$alreadyDisabled.Add($item)
            continue
        }

        if ($protectSystemItems -and
            [bool](Get-GuardPropertyValue -InputObject $item -Names @('IsSystemProtected'))) {
            [void]$protectedSkipped.Add($item)
            continue
        }

        if ($IsDryRun) {
            [void]$wouldDisable.Add($item)
            continue
        }

        $snapshotPath = Get-GuardInitialSnapshotPath
        if (-not (Test-Path -LiteralPath $snapshotPath -PathType Leaf)) {
            $null = Save-SGBackupSnapshot -IsInitial
        }

        $stateRes = Set-SGStartupItemState -Item $item -Enable $false
        if ($stateRes -and $stateRes.Success) {
            if ($stateRes.Changed) {
                [void]$disabled.Add($item)
                Write-GuardLog -Level 'ACTION' -Message ("已禁用非白名单启动项：{0}" -f $itemId)
            }
        }
        else {
            $errMsg = if ($stateRes) { [string]$stateRes.Message } else { '未知错误' }
            Write-GuardLog -Level 'WARN' -Message ("未能禁用启动项 {0}：{1}" -f $itemId, $errMsg)
        }
    }

    return [pscustomobject]@{
        SafeExit            = $false
        Scope               = $RequestedScope
        DryRun              = $IsDryRun
        WouldDisable        = @($wouldDisable.ToArray())
        Allowed             = @($allowedItems.ToArray())
        ProtectedSkipped    = @($protectedSkipped.ToArray())
        AlreadyDisabled     = @($alreadyDisabled.ToArray())
        SkippedAdmin        = @($skippedAdmin.ToArray())
        SkippedAdminCount   = $skippedAdmin.Count
        Disabled            = @($disabled.ToArray())
    }
}

function Write-GuardSummary {
    param(
        [Parameter(Mandatory = $true)]$Summary,
        [switch]$SuppressConsole
    )

    $message = 'Scope={0}; Disabled={1}; WouldDisable={2}; Allowed={3}; ProtectedSkipped={4}; AlreadyDisabled={5}; SkippedAdmin={6}' -f `
        $Summary.Scope,
        @($Summary.Disabled).Count,
        @($Summary.WouldDisable).Count,
        @($Summary.Allowed).Count,
        @($Summary.ProtectedSkipped).Count,
        @($Summary.AlreadyDisabled).Count,
        $Summary.SkippedAdminCount

    Write-GuardLog -Level 'INFO' -Message $message

    if (-not $SuppressConsole) {
        Write-Output $Summary
    }
}

function Get-GuardTaskInfo {
    param([Parameter(Mandatory = $true)][string]$TaskName)

    try {
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop
        $info = $null
        try {
            $info = Get-ScheduledTaskInfo -TaskName $TaskName -ErrorAction Stop
        }
        catch {
            # A task may be registered but not have run yet.
        }

        return [pscustomobject]@{
            Installed       = $true
            State           = [string]$task.State
            LastRunTime     = if ($null -ne $info) { $info.LastRunTime } else { $null }
            LastTaskResult  = if ($null -ne $info) { $info.LastTaskResult } else { $null }
        }
    }
    catch {
        return [pscustomobject]@{
            Installed       = $false
            State           = $null
            LastRunTime     = $null
            LastTaskResult  = $null
        }
    }
}

function ConvertTo-GuardTaskArgumentPath {
    param([Parameter(Mandatory = $true)][string]$Path)

    return '"' + $Path.Replace('"', '\"') + '"'
}

function Install-GuardTasks {
    if (-not (Test-SGAdmin)) {
        $result = [pscustomobject]@{
            Success = $false
            Error   = 'InstallTasks 需要管理员权限。'
        }
        Write-GuardLog -Level 'ERROR' -Message $result.Error
        return $result
    }

    Import-Module ScheduledTasks -ErrorAction Stop

    $scriptPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'StartupGuard.ps1'))
    $quotedScriptPath = ConvertTo-GuardTaskArgumentPath -Path $scriptPath
    $executable = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $vbsPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'RunGuardHidden.vbs'))
    $wscriptExe = Join-Path $env:SystemRoot 'System32\wscript.exe'

    $machineAction = New-ScheduledTaskAction -Execute $executable -Argument (
        '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File {0} -Mode Enforce -Scope Machine -Silent' -f $quotedScriptPath
    )
    if ((Test-Path -LiteralPath $vbsPath -PathType Leaf) -and (Test-Path -LiteralPath $wscriptExe -PathType Leaf)) {
        $quotedVbsPath = ConvertTo-GuardTaskArgumentPath -Path $vbsPath
        $userAction = New-ScheduledTaskAction -Execute $wscriptExe -Argument (
            '//B //Nologo {0} All Enforce' -f $quotedVbsPath
        )
    }
    else {
        $userAction = New-ScheduledTaskAction -Execute $executable -Argument (
            '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File {0} -Mode Enforce -Scope All -Silent' -f $quotedScriptPath
        )
    }

    $machineTrigger = New-ScheduledTaskTrigger -AtStartup
    $currentUser = '{0}\{1}' -f $env:USERDOMAIN, $env:USERNAME
    $logonTrigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
    $repeatTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
        -RepetitionInterval (New-TimeSpan -Minutes 20) `
        -RepetitionDuration (New-TimeSpan -Days 3650)

    $machinePrincipal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' `
        -LogonType ServiceAccount -RunLevel Highest
    $userPrincipal = New-ScheduledTaskPrincipal -UserId $currentUser `
        -LogonType Interactive -RunLevel Highest

    $machineSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries -StartWhenAvailable -Priority 4

    $userSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries -StartWhenAvailable -Priority 4 `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

    $machineTask = New-ScheduledTask -Action $machineAction -Trigger $machineTrigger `
        -Principal $machinePrincipal -Settings $machineSettings
    $userTask = New-ScheduledTask -Action $userAction `
        -Trigger @($logonTrigger, $repeatTrigger) `
        -Principal $userPrincipal -Settings $userSettings

    Register-ScheduledTask -TaskName 'StartupGuard_BootMachine' -InputObject $machineTask `
        -Force -ErrorAction Stop | Out-Null
    Register-ScheduledTask -TaskName 'StartupGuard_LogonUser' -InputObject $userTask `
        -Force -ErrorAction Stop | Out-Null

    $machineStatus = Get-GuardTaskInfo -TaskName 'StartupGuard_BootMachine'
    $userStatus = Get-GuardTaskInfo -TaskName 'StartupGuard_LogonUser'
    $success = $machineStatus.Installed -and $userStatus.Installed

    $result = [pscustomobject]@{
        Success             = $success
        BootMachine         = $machineStatus
        LogonUser           = $userStatus
        ScriptPath          = $scriptPath
        RepetitionDays      = 3650
    }

    if ($success) {
        Write-GuardLog -Level 'INFO' -Message 'StartupGuard 双层计划任务安装并验证成功。'
    }
    else {
        Write-GuardLog -Level 'ERROR' -Message 'StartupGuard 计划任务注册后验证失败。'
    }

    return $result
}

function Uninstall-GuardTasks {
    Import-Module ScheduledTasks -ErrorAction Stop

    $removed = New-Object System.Collections.ArrayList
    $notFound = New-Object System.Collections.ArrayList
    foreach ($taskName in @('StartupGuard_BootMachine', 'StartupGuard_LogonUser')) {
        try {
            $null = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction Stop
            [void]$removed.Add($taskName)
        }
        catch {
            [void]$notFound.Add($taskName)
        }
    }

    Write-GuardLog -Level 'INFO' -Message (
        '计划任务卸载完成；Removed={0}; NotFound={1}' -f $removed.Count, $notFound.Count
    )

    return [pscustomobject]@{
        Success  = $true
        Removed  = @($removed.ToArray())
        NotFound = @($notFound.ToArray())
    }
}

function Get-GuardStatus {
    $whitelistPath = Get-GuardWhitelistPath
    $whitelistCount = 0

    if (Test-Path -LiteralPath $whitelistPath -PathType Leaf) {
        try {
            $whitelist = Get-SGWhitelist
            $whitelistCount = (Get-GuardAllowedIds -Whitelist $whitelist).Count
        }
        catch {
            $whitelistCount = 0
        }
    }

    $snapshotPath = Get-GuardInitialSnapshotPath

    return [pscustomobject]@{
        IsAdmin             = [bool](Test-SGAdmin)
        WhitelistExists     = (Test-Path -LiteralPath $whitelistPath -PathType Leaf)
        WhitelistCount      = $whitelistCount
        InitialBackupExists = (Test-Path -LiteralPath $snapshotPath -PathType Leaf)
        BootMachine         = Get-GuardTaskInfo -TaskName 'StartupGuard_BootMachine'
        LogonUser           = Get-GuardTaskInfo -TaskName 'StartupGuard_LogonUser'
    }
}

try {
    switch ($Mode) {
        'Enforce' {
            $summary = Get-GuardEnforcementPlan -RequestedScope $Scope -IsDryRun $false
            Write-GuardSummary -Summary $summary -SuppressConsole:$Silent
            break
        }

        'DryRun' {
            $summary = Get-GuardEnforcementPlan -RequestedScope $Scope -IsDryRun $true
            Write-GuardLog -Level 'INFO' -Message (
                'DryRun；WouldDisable={0}; Allowed={1}; ProtectedSkipped={2}; AlreadyDisabled={3}; SkippedAdmin={4}' -f
                @($summary.WouldDisable).Count,
                @($summary.Allowed).Count,
                @($summary.ProtectedSkipped).Count,
                @($summary.AlreadyDisabled).Count,
                $summary.SkippedAdminCount
            )
            if (-not $Silent) {
                Write-Output $summary
            }
            break
        }

        'Restore' {
            $restoreResult = Restore-SGFromBackup -BackupPath $BackupPath
            Write-GuardLog -Level 'INFO' -Message '已执行备份恢复。'
            if (-not $Silent) {
                Write-Output $restoreResult
            }
            break
        }

        'InstallTasks' {
            $installResult = Install-GuardTasks
            if (-not $Silent) {
                Write-Output $installResult
            }
            if (-not $installResult.Success) {
                exit 1
            }
            break
        }

        'UninstallTasks' {
            $uninstallResult = Uninstall-GuardTasks
            if (-not $Silent) {
                Write-Output $uninstallResult
            }
            break
        }

        'Status' {
            $status = Get-GuardStatus
            if (-not $Silent) {
                Write-Output $status
            }
            break
        }

        'ScanJson' {
            $scanItems = Get-GuardItems -IncludeSystemTasks:$IncludeSystemTasks
            $json = ConvertTo-Json -InputObject @($scanItems) -Depth 20
            if (-not $Silent) {
                [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
                [Console]::WriteLine($json)
            }
            break
        }
    }
}
catch {
    $errorMessage = $_.Exception.Message
    Write-GuardLog -Level 'ERROR' -Message $errorMessage
    if (-not $Silent) {
        [Console]::Error.WriteLine($errorMessage)
    }
    exit 1
}