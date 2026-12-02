# StartupCore.ps1
# 含中文的脚本文件保存为 UTF-8 with BOM，供 Windows PowerShell 5.1 正确读取。
# 配置、快照和日志由脚本以无 BOM 的 UTF-8 写入。

$script:SGRoot = $PSScriptRoot
$script:SGUtf8 = [System.Text.UTF8Encoding]::new($false)
$script:SGFileCache = @{}
$script:SGRegView = [Microsoft.Win32.RegistryView]::Registry32
if ([Environment]::Is64BitOperatingSystem) {
    $script:SGRegView = [Microsoft.Win32.RegistryView]::Registry64
}

function Get-SGPaths {
    $root = $script:SGRoot
    $config = Join-Path $root 'config'
    $backup = Join-Path $root 'backup'
    $logs = Join-Path $root 'logs'
    foreach ($directory in @($config, $backup, $logs)) {
        $null = [IO.Directory]::CreateDirectory($directory)
    }
    @{
        Root = $root; ConfigDir = $config; BackupDir = $backup; LogDir = $logs
        WhitelistPath = (Join-Path $config 'whitelist.json')
        SettingsPath = (Join-Path $config 'settings.json')
        InitialBackupPath = (Join-Path $backup 'initial_snapshot.json')
        LogPath = (Join-Path $logs 'guard.log')
    }
}

function Write-SGLog {
    param([Parameter(Mandatory)][string]$Message,
          [ValidateSet('INFO','WARN','ERROR','ACTION')][string]$Level = 'INFO')
    try {
        $line = '[{0:yyyy-MM-dd HH:mm:ss}] [{1}] {2}{3}' -f
            (Get-Date), $Level, ($Message -replace '[\r\n]+', ' '), [Environment]::NewLine
        [IO.File]::AppendAllText((Get-SGPaths).LogPath, $line, $script:SGUtf8)
    } catch {
        Write-Verbose ('StartupGuard 日志写入失败：{0}' -f $_.Exception.Message)
    }
}

function Test-SGAdmin {
    $identity = $null
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
    finally { if ($null -ne $identity) { $identity.Dispose() } }
}

function Get-SGUserSid {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try { return $identity.User.Value }
    finally { $identity.Dispose() }
}

function Enter-SGWriteLock {
    $path = Join-Path (Get-SGPaths).ConfigDir '.startupguard.lock'
    for ($attempt = 0; $attempt -lt 100; $attempt++) {
        try {
            return [IO.File]::Open($path, [IO.FileMode]::OpenOrCreate,
                [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        } catch [IO.IOException] {
            if ($attempt -eq 99) { throw }
            Start-Sleep -Milliseconds 100
        }
    }
}

function Read-SGJson {
    param([string]$Path, $Default)
    if (-not [IO.File]::Exists($Path)) { return $Default }
    $value = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path, $script:SGUtf8)) -ErrorAction Stop
    if ($null -eq $value) { throw "JSON 文件为空或无效：$Path" }
    return $value
}

function Write-SGJson {
    param([string]$Path, [Parameter(Mandatory)]$Value)
    $temp = Join-Path ([IO.Path]::GetDirectoryName($Path)) ('.sg-' + [guid]::NewGuid().ToString('N'))
    try {
        $json = ConvertTo-Json -InputObject $Value -Depth 6 -ErrorAction Stop
        [IO.File]::WriteAllText($temp, $json, $script:SGUtf8)
        if ([IO.File]::Exists($Path)) {
            try {
                [IO.File]::Replace($temp, $Path, [NullString]::Value)
            } catch {
                [IO.File]::Copy($temp, $Path, $true)
                [IO.File]::Delete($temp)
            }
        }
        else { [IO.File]::Move($temp, $Path) }
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function ConvertTo-SGMap {
    param($Object)
    $map = @{}
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($key in $Object.Keys) { $map[[string]$key] = $Object[$key] }
    } elseif ($null -ne $Object) {
        foreach ($property in $Object.PSObject.Properties) { $map[$property.Name] = $property.Value }
    }
    return $map
}

function Get-SGWhitelist {
    $default = @{ Version = 1; UpdatedAt = $null; AllowedIds = @(); ItemsMeta = @{} }
    $data = Read-SGJson (Get-SGPaths).WhitelistPath $default
    [pscustomobject]@{
        Version = [int]$data.Version; UpdatedAt = $data.UpdatedAt
        AllowedIds = [string[]]@($data.AllowedIds | Where-Object { $_ -is [string] -and $_.Trim() })
        ItemsMeta = (ConvertTo-SGMap $data.ItemsMeta)
    }
}

function Save-SGWhitelist {
    param([Parameter(Mandatory)]$WhitelistObj)
    $ids = [string[]]@($WhitelistObj.AllowedIds | Where-Object { $_ -is [string] -and $_.Trim() } |
        Select-Object -Unique)
    $data = @{
        Version = 1; UpdatedAt = [DateTime]::UtcNow.ToString('o'); AllowedIds = $ids
        ItemsMeta = (ConvertTo-SGMap $WhitelistObj.ItemsMeta)
    }
    $lock = Enter-SGWriteLock
    try { Write-SGJson (Get-SGPaths).WhitelistPath $data }
    finally { $lock.Dispose() }
}

function Get-SGSettings {
    $data = Read-SGJson (Get-SGPaths).SettingsPath @{ ProtectSystemItems = $true }
    [pscustomobject]@{ ProtectSystemItems = -not ($data.ProtectSystemItems -is [bool] -and $data.ProtectSystemItems -eq $false) }
}

function Save-SGSettings {
    param([Parameter(Mandatory)][Alias('Settings')]$SettingsObj)
    if ($SettingsObj.ProtectSystemItems -isnot [bool]) { throw 'ProtectSystemItems 必须为布尔值。' }
    $lock = Enter-SGWriteLock
    try {
        Write-SGJson (Get-SGPaths).SettingsPath @{ ProtectSystemItems = $SettingsObj.ProtectSystemItems }
    } finally { $lock.Dispose() }
}

function Get-SGStableId {
    param([string]$SourceType, [string]$Scope, [string]$Location, [string]$EntryName)
    $parts = foreach ($part in @($SourceType, $Scope, $Location, $EntryName)) {
        $part.ToLowerInvariant().Replace('%', '%25').Replace('|', '%7C')
    }
    return ($parts -join '|')
}

function Get-SGLocalFilePath {
    param([string]$Path, [switch]$Search)
    if (-not $Path -or $Path -match '^(?:[\\/]{2}|[A-Za-z]:[^\\/])') { return }
    $candidates = @()
    if ($Path -match '^[A-Za-z]:[\\/]') {
        $candidates = @($Path)
    } elseif ($Search -and $Path -notmatch '[\\/:]') {
        $names = @($Path)
        if (-not [IO.Path]::HasExtension($Path)) { $names += "$Path.exe", "$Path.com" }
        foreach ($directory in @("$env:SystemRoot\System32", $env:SystemRoot) + @($env:Path -split ';')) {
            $directory = $directory.Trim().Trim('"')
            if ($directory -notmatch '^[A-Za-z]:[\\/]') { continue }
            foreach ($name in $names) { $candidates += [IO.Path]::Combine($directory, $name) }
        }
    }
    foreach ($candidate in $candidates) {
        try {
            $fullPath = [IO.Path]::GetFullPath($candidate)
            if ([IO.File]::Exists($fullPath)) { return $fullPath }
        } catch { continue }
    }
}

function Split-SGCommand {
    param([string]$Command, [string]$WorkingDirectory)
    $text = [Environment]::ExpandEnvironmentVariables($Command).Trim()
    if (-not $text) { return }
    if ($text -match '^"([^"]+)"\s*(.*)$') {
        $candidates = @([pscustomobject]@{ File = $Matches[1]; Args = $Matches[2] })
    } else {
        $candidates = foreach ($match in [regex]::Matches($text, '[^\s]+')) {
            $end = $match.Index + $match.Length
            [pscustomobject]@{ File = $text.Substring(0, $end); Args = $text.Substring($end).TrimStart() }
        }
    }
    foreach ($candidate in $candidates) {
        $file = $candidate.File
        if ($file -match '^\\SystemRoot\\') { $file = $env:SystemRoot + $file.Substring(11) }
        if ($WorkingDirectory -match '^[A-Za-z]:[\\/]' -and -not [IO.Path]::IsPathRooted($file)) {
            $path = Get-SGLocalFilePath ([IO.Path]::Combine($WorkingDirectory, $file))
            if ($path) { return [pscustomobject]@{ Path = $path; Args = $candidate.Args } }
        }
        $path = Get-SGLocalFilePath $file -Search
        if ($path) { return [pscustomobject]@{ Path = $path; Args = $candidate.Args } }
    }
}

function Get-SGShortcut {
    param([string]$Path)
    $shell = $link = $null
    try {
        $shell = New-Object -ComObject WScript.Shell -ErrorAction Stop
        $link = $shell.CreateShortcut($Path)
        if ($link.TargetPath) {
            [pscustomobject]@{
                Command = ('"{0}" {1}' -f $link.TargetPath, $link.Arguments).TrimEnd()
                WorkingDirectory = [Environment]::ExpandEnvironmentVariables([string]$link.WorkingDirectory)
            }
        }
    } finally {
        foreach ($object in @($link, $shell)) {
            if ($null -ne $object) { $null = [Runtime.InteropServices.Marshal]::FinalReleaseComObject($object) }
        }
    }
}

function Resolve-SGCommandTarget {
    param([string]$Command, [int]$Depth, [string]$WorkingDirectory)
    if ($Depth -gt 5 -or -not $Command) { return }
    $parts = Split-SGCommand $Command $WorkingDirectory
    if (-not $parts) { return }
    $nested = $null
    switch -Regex ([IO.Path]::GetFileName($parts.Path)) {
        '\.lnk$' {
            $link = Get-SGShortcut $parts.Path
            if ($link) { return (Resolve-SGCommandTarget $link.Command ($Depth + 1) $link.WorkingDirectory) }
            return
        }
        '^cmd(?:\.exe)?$' {
            if ($parts.Args -match '(?i)(?:^|\s)/[ck]\s*(.+)$') {
                $nested = $Matches[1].Trim()
                if ($nested -match '^"".*"$') { $nested = $nested.Substring(1, $nested.Length - 2) }
                if ($nested -match '[&|<>]') { $nested = $null }
            }
        }
        '^rundll32(?:\.exe)?$' {
            if ($parts.Args -match '^\s*("[^"]+"|[^,]+)\s*,') { $nested = $Matches[1].Trim() }
        }
        '^(?:wscript|cscript)(?:\.exe)?$' {
            $nested = $parts.Args -replace '^(?://\S+\s+)+', ''
        }
        '^(?:powershell|pwsh)(?:\.exe)?$' {
            if ($parts.Args -match '(?i)(?:^|\s)-(?:file|f)\s+(.+)$') { $nested = $Matches[1] }
        }
    }
    if ($nested) {
        $target = Resolve-SGCommandTarget $nested ($Depth + 1) $WorkingDirectory
        if ($target) { return $target }
    }
    return $parts.Path
}

function Resolve-SGExecutablePath {
    param([AllowNull()][AllowEmptyString()][string]$Command)
    try { Resolve-SGCommandTarget $Command 0 '' }
    catch { return $null }
}

function Get-SGFileMeta {
    param([AllowNull()][AllowEmptyString()][string]$FilePath)
    $meta = [pscustomobject]@{ Publisher = ''; Description = ''; Issuer = ''; IsMicrosoftSigned = $false }
    if (-not $FilePath) { return $meta }
    try {
        $file = [IO.FileInfo]::new($FilePath)
        if (-not $file.Exists) { return $meta }
        $stamp = '{0}:{1}' -f $file.LastWriteTimeUtc.Ticks, $file.Length
        if ($script:SGFileCache.ContainsKey($FilePath) -and $script:SGFileCache[$FilePath].Stamp -eq $stamp) {
            return $script:SGFileCache[$FilePath].Meta
        }
        try {
            $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($FilePath)
            $meta.Publisher = [string]$version.CompanyName
            $meta.Description = [string]$version.FileDescription
        } catch { }
        if ($file.Extension -match '^\.(exe|com|dll|sys|ocx|cpl|scr|ps1|psm1|msi|vbs|js|wsf|cat)$') {
            try {
                $signature = Get-AuthenticodeSignature -LiteralPath $FilePath -ErrorAction Stop
                $certificate = $signature.SignerCertificate
                if ($certificate) {
                    $meta.Issuer = $certificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $true)
                    $signer = $certificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
                    if ($signature.Status -eq 'Valid') {
                        if ($signer) { $meta.Publisher = $signer }
                        $meta.IsMicrosoftSigned = $signer -match '^(Microsoft Windows(?: Publisher| Hardware Compatibility Publisher)?|Microsoft Corporation)$'
                    }
                }
            } catch { }
        }
        $script:SGFileCache[$FilePath] = @{ Stamp = $stamp; Meta = $meta }
    } catch { }
    return $meta
}

function Open-SGRegistryKey {
    param([string]$Path, [switch]$Writable, [switch]$Create)
    if ($Path -notmatch '^(HKCU|HKLM):\\(.+)$') { throw "无效的注册表路径：$Path" }
    $subKey = $Matches[2]
    $hive = [Microsoft.Win32.RegistryHive]::CurrentUser
    if ($Matches[1] -eq 'HKLM') { $hive = [Microsoft.Win32.RegistryHive]::LocalMachine }
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, $script:SGRegView)
    try {
        if ($Create) { return $base.CreateSubKey($subKey) }
        return $base.OpenSubKey($subKey, [bool]$Writable)
    } finally { $base.Dispose() }
}

function Read-SGRegistryValue {
    param([string]$Path, [AllowEmptyString()][string]$Name)
    $key = Open-SGRegistryKey $Path
    if ($null -eq $key) { return }
    try {
        if ($key.GetValueNames() -contains $Name) {
            [pscustomobject]@{
                Kind = [string]$key.GetValueKind($Name)
                Data = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            }
        }
    } finally { $key.Dispose() }
}

function Set-SGRegistryValue {
    param([string]$Path, [string]$Name, $Value, [string]$Kind, [switch]$Create, [switch]$Remove)
    $key = Open-SGRegistryKey $Path -Writable -Create:$Create
    if ($null -eq $key) {
        if ($Remove) { return }
        throw "注册表键已不存在：$Path"
    }
    try {
        if ($Remove) { $key.DeleteValue($Name, $false) }
        else { $key.SetValue($Name, $Value, [Microsoft.Win32.RegistryValueKind]$Kind) }
    } finally { $key.Dispose() }
}

function Get-SGRunSources {
    foreach ($hive in 'HKCU','HKLM') {
        foreach ($view in 'Native','WOW32') {
            if ($view -eq 'WOW32' -and -not [Environment]::Is64BitOperatingSystem) { continue }
            $root = "${hive}:\Software\Microsoft\Windows\CurrentVersion"
            $location = $root
            $approved = "$root\Explorer\StartupApproved\Run"
            if ($view -eq 'WOW32') {
                $location = "${hive}:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion"
                $approved += '32'
            }
            $scope = 'User'
            if ($hive -eq 'HKLM') { $scope = 'Machine' }
            @{ Type = 'RegistryRun'; Scope = $scope; Path = "$location\Run"; Approved = $approved }
            @{ Type = 'RegistryRunOnce'; Scope = $scope; Path = "$location\RunOnce"; Approved = $null }
        }
    }
}

function Test-SGProtectedFile {
    param([string]$Path, $Meta)
    if (-not $Path) { return $false }
    $file = [IO.Path]::GetFileNameWithoutExtension($Path)
    if ($file -match '^(OneDrive(?:Setup)?|msedge(?:webview2|update)?|msteams|ms-teams|Teams|QQ|WeChat|Weixin|Steam|cloudmusic)$') {
        return $false
    }
    $windows = [regex]::Escape($env:SystemRoot.TrimEnd('\'))
    $systemDirectory = $Path -match "^$windows\\(?:System32|SysWOW64)\\"
    $defender = $Path -match '\\(?:Windows Defender|Windows Defender Advanced Threat Protection)\\'
    if ($file -match '^(SecurityHealth(?:Systray|Service|Host)?|ctfmon|MsMpEng|MpCmdRun|MpDefenderCoreService|NisSrv|Sense|smartscreen)$') {
        return ($systemDirectory -or $Meta.IsMicrosoftSigned -or $defender)
    }
    if ($file -match '^(RtkAudUService(?:64)?|RAVCpl64|RAVBg64|RtkNGUI64|Realtek.*|igfx.*|hkcmd|nvcontainer|NvBackend|NvCplDaemon|AMDRSServ|atiesrxx|atieclxx|audiodg)$') {
        return ($systemDirectory -or $Meta.IsMicrosoftSigned)
    }
    return ($Meta.IsMicrosoftSigned -and ($systemDirectory -or $defender))
}

function New-SGStartupItem {
    param([string]$Type, [string]$Scope, [string]$Location, [string]$Name, [string]$Command,
          [bool]$Enabled, [hashtable]$Raw, [string]$DisplayName, [string]$ExecutablePath,
          [switch]$Protected)
    if (-not $ExecutablePath -and $Command) { $ExecutablePath = Resolve-SGExecutablePath $Command }
    $meta = Get-SGFileMeta $ExecutablePath
    $system = [bool]($Protected -or (Test-SGProtectedFile $ExecutablePath $meta))
    $badge = '第三方软件'
    if ($meta.IsMicrosoftSigned) { $badge = '微软应用' }
    if ($system) { $badge = '系统保护(建议保留)' }
    if (-not $DisplayName) { $DisplayName = $Name }
    if (-not $ExecutablePath) { $ExecutablePath = $null }
    $stateText = '已禁用'
    if ($Enabled) { $stateText = '已启用' }
    $labels = @{
        RegistryRun = '注册表 Run'; RegistryRunOnce = '注册表 RunOnce'
        StartupFolder = '启动文件夹'; ScheduledTask = '计划任务'; UWP = 'UWP 启动任务'
    }
    [pscustomobject]@{
        Id = (Get-SGStableId $Type $Scope $Location $Name)
        Name = $Name; DisplayName = $DisplayName; SourceType = $Type; SourceLabel = $labels[$Type]
        Scope = $Scope; Location = $Location; EntryName = $Name; Command = $Command
        ExecutablePath = $ExecutablePath; Publisher = $meta.Publisher; Description = $meta.Description
        IsEnabled = $Enabled; StateText = $stateText; IsSystemProtected = $system; RiskBadge = $badge
        RequiresAdmin = ($Scope -eq 'Machine' -or $Type -eq 'ScheduledTask'); RawMeta = $Raw
    }
}

function Get-SGApprovedState {
    param([string]$Path, [string]$Name, [hashtable]$Raw)
    $value = Read-SGRegistryValue $Path $Name
    $Raw.ApprovedKeyPath = $Path
    $Raw.ApprovedValueName = $Name
    $Raw.ApprovedKind = $null
    $Raw.ApprovedData = $null
    if ($null -eq $value) { return $true }
    $Raw.ApprovedKind = $value.Kind
    if ($value.Kind -ne 'Binary') { return $true }
    $bytes = [byte[]]$value.Data
    $Raw.ApprovedData = [Convert]::ToBase64String($bytes)
    return ($bytes.Length -eq 0 -or (($bytes[0] -band 1) -eq 0))
}

function Get-SGRunOnceLedgerPath {
    Join-Path (Get-SGPaths).ConfigDir 'disabled_runonce.json'
}

function Get-SGRunOnceLedger {
    $data = ConvertTo-SGMap (Read-SGJson (Get-SGRunOnceLedgerPath) @{})
    foreach ($record in $data.Values) {
        if ($null -eq $record -or -not $record.Location -or -not $record.EntryName -or
            $record.Command -isnot [string] -or $record.ValueKind -notin @('String','ExpandString') -or
            -not $record.UserSid) { throw 'RunOnce 备份记录格式无效。' }
    }
    return $data
}

function Add-SGScanWarning {
    param([System.Collections.Generic.List[string]]$Warnings, [string]$Source, $Failure)
    $message = '{0}：{1}' -f $Source, $Failure.Exception.Message
    $Warnings.Add($message)
    Write-SGLog $message WARN
}

function Find-SGStartupItems {
    param([bool]$IncludeSystemTasks, [System.Collections.Generic.List[string]]$Warnings)
    $sid = Get-SGUserSid
    $ledger = @{}
    try { $ledger = Get-SGRunOnceLedger }
    catch { Add-SGScanWarning $Warnings 'RunOnce 备份' $_ }
    foreach ($source in Get-SGRunSources) {
        try {
            $seen = @{}
            $key = Open-SGRegistryKey $source.Path
            if ($null -ne $key) {
                try {
                    foreach ($name in $key.GetValueNames()) {
                        if (-not $name) { continue }
                        $seen[$name] = $true
                        try {
                            $kind = [string]$key.GetValueKind($name)
                            if ($kind -notin @('String','ExpandString')) { continue }
                            $command = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                            $raw = @{ ValueKind = $kind }
                            $enabled = $true
                            if ($source.Approved) { $enabled = Get-SGApprovedState $source.Approved $name $raw }
                            New-SGStartupItem $source.Type $source.Scope $source.Path $name $command $enabled $raw
                        } catch { Add-SGScanWarning $Warnings "$($source.Path)\$name" $_ }
                    }
                } finally { $key.Dispose() }
            }
            if ($source.Type -eq 'RegistryRunOnce') {
                foreach ($id in $ledger.Keys) {
                    $record = $ledger[$id]
                    if ($record.Location -ne $source.Path -or $seen.ContainsKey([string]$record.EntryName) -or
                        ($source.Scope -eq 'User' -and $record.UserSid -ne $sid)) { continue }
                    if ($id -ne (Get-SGStableId $source.Type $source.Scope $source.Path $record.EntryName)) { continue }
                    New-SGStartupItem $source.Type $source.Scope $source.Path $record.EntryName $record.Command $false @{
                        ValueKind = $record.ValueKind
                    }
                }
            }
        } catch { Add-SGScanWarning $Warnings $source.Path $_ }
    }

    foreach ($folder in 'Startup','CommonStartup') {
        try {
            $scope = 'User'
            $hive = 'HKCU'
            if ($folder -eq 'CommonStartup') { $scope = 'Machine'; $hive = 'HKLM' }
            $path = [Environment]::GetFolderPath([Environment+SpecialFolder]$folder)
            if (-not $path -or -not [IO.Directory]::Exists($path)) { continue }
            $approved = "${hive}:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder"
            foreach ($file in Get-ChildItem -LiteralPath $path -File -Force -ErrorAction Stop) {
                if ($file.Name -ieq 'desktop.ini') { continue }
                try {
                    $raw = @{ FilePath = $file.FullName }
                    $command = '"{0}"' -f $file.FullName
                    $target = $file.FullName
                    if ($file.Extension -ieq '.lnk') {
                        $target = $null
                        try {
                            $link = Get-SGShortcut $file.FullName
                            if ($link) {
                                $command = $link.Command
                                $target = Resolve-SGCommandTarget $command 0 $link.WorkingDirectory
                            }
                        } catch { Write-SGLog ("无法解析快捷方式：{0}" -f $file.FullName) WARN }
                    }
                    $enabled = Get-SGApprovedState $approved $file.Name $raw
                    New-SGStartupItem StartupFolder $scope $path $file.Name $command $enabled $raw $file.BaseName $target
                } catch { Add-SGScanWarning $Warnings $file.FullName $_ }
            }
        } catch { Add-SGScanWarning $Warnings $folder $_ }
    }

    try {
        foreach ($task in Get-ScheduledTask -ErrorAction Stop) {
            try {
                if ($task.TaskName -like 'StartupGuard_*') { continue }
                $system = ($task.TaskPath -like '\Microsoft\Windows\*') -or
                          ($task.TaskPath -like '\SoftLanding\*') -or
                          ($task.TaskPath -like '\Microsoft\XblGameSave\*')
                if ($system -and -not $IncludeSystemTasks) { continue }
                $startupTrigger = $false
                foreach ($trigger in $task.Triggers) {
                    $cName = [string]$trigger.CimClass.CimClassName
                    $tNames = $trigger.PSObject.TypeNames -join ' '
                    if ($cName -in @('MSFT_TaskBootTrigger','MSFT_TaskLogonTrigger') -or
                        $tNames -match 'MSFT_Task(?:Boot|Logon)Trigger\b') {
                        $startupTrigger = $true
                        break
                    }
                    if (-not $system -and (
                        $cName -in @('MSFT_TaskTimeTrigger','MSFT_TaskDailyTrigger','MSFT_TaskWeeklyTrigger','MSFT_TaskSessionStateChangeTrigger','MSFT_TaskEventTrigger','MSFT_TaskIdleTrigger','MSFT_TaskRegistrationTrigger') -or
                        $tNames -match 'MSFT_Task(?:Time|Daily|Weekly|SessionStateChange|Event|Idle|Registration)Trigger\b'
                    )) {
                        $startupTrigger = $true
                        break
                    }
                }
                if (-not $startupTrigger) { continue }
                $firstPath = $null
                $commands = @(foreach ($action in $task.Actions) {
                    if (-not $action.Execute) { continue }
                    $command = ('"{0}" {1}' -f $action.Execute.Trim('"'), $action.Arguments).TrimEnd()
                    $target = Resolve-SGCommandTarget $command 0 ([string]$action.WorkingDirectory)
                    if (-not $firstPath) { $firstPath = $target }
                    if (Test-SGProtectedFile $target (Get-SGFileMeta $target)) { $system = $true }
                    $command
                })
                $raw = @{ TaskPath = [string]$task.TaskPath; TaskName = [string]$task.TaskName }
                $taskEnabled = ($task.State -ne 'Disabled')
                if ($null -ne $task.Settings -and $null -ne $task.Settings.Enabled) {
                    $taskEnabled = [bool]$task.Settings.Enabled
                }
                New-SGStartupItem ScheduledTask Machine $task.TaskPath $task.TaskName ($commands -join ' ; ') `
                    $taskEnabled $raw -ExecutablePath $firstPath -Protected:$system
            } catch { Add-SGScanWarning $Warnings "$($task.TaskPath)$($task.TaskName)" $_ }
        }
    } catch { Add-SGScanWarning $Warnings '计划任务' $_ }

    $root = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
    try {
        $key = Open-SGRegistryKey $root
        if ($null -ne $key) {
            try {
                foreach ($family in $key.GetSubKeyNames()) {
                    try {
                        $package = $key.OpenSubKey($family)
                        if ($null -eq $package) { continue }
                        try {
                            foreach ($name in $package.GetSubKeyNames()) {
                                if ($name -in @('PSR', 'Schemas', 'PersistedStorageItemTable', 'ApplicationContentUriRules', 'SplashScreen')) { continue }
                                $path = "$root\$family\$name"
                                try {
                                    $state = Read-SGRegistryValue $path 'State'
                                    if ($null -eq $state -or $state.Kind -ne 'DWord') { continue }
                                    $display = $family -replace '_[^_]+$', ''
                                    $protected = $display -match '^Microsoft\.(SecHealthUI|Windows\.SecHealthUI|Windows\.Defender|Windows\.InputApp)$'
                                    New-SGStartupItem UWP User $path $name '' ($state.Data -in @(2,4)) @{
                                        UwpKeyPath = $path; PackageFamilyName = $family; State = [int]$state.Data
                                    } $display -Protected:$protected
                                } catch [System.Security.SecurityException] { continue }
                                  catch [System.UnauthorizedAccessException] { continue }
                                  catch {
                                    if ($_.Exception.Message -match 'not allowed|拒绝访问') { continue }
                                    Add-SGScanWarning $Warnings $path $_
                                }
                            }
                        } finally { $package.Dispose() }
                    } catch { Add-SGScanWarning $Warnings "$root\$family" $_ }
                }
            } finally { $key.Dispose() }
        }
    } catch { Add-SGScanWarning $Warnings 'UWP 启动任务' $_ }
}

function Get-SGAllStartupItems {
    param([switch]$IncludeSystemTasks)
    $warnings = [System.Collections.Generic.List[string]]::new()
    Find-SGStartupItems ([bool]$IncludeSystemTasks) $warnings
}

function Write-SGSnapshot {
    param([AllowEmptyCollection()][object[]]$Items,
          [System.Collections.Generic.List[string]]$Warnings, [switch]$IsInitial)
    $paths = Get-SGPaths
    $now = Get-Date
    $stem = 'snapshot_' + $now.ToString('yyyyMMdd_HHmmss')
    $path = Join-Path $paths.BackupDir ($stem + '.json')
    for ($index = 1; [IO.File]::Exists($path); $index++) {
        $path = Join-Path $paths.BackupDir ('{0}_{1:D3}.json' -f $stem, $index)
    }
    $snapshot = @{
        Version = 1; CreatedAt = $now.ToUniversalTime().ToString('o')
        UserSid = (Get-SGUserSid); ComputerName = [Environment]::MachineName
        Items = @($Items); ScanWarnings = $Warnings.ToArray()
    }
    Write-SGJson $path $snapshot
    if ($IsInitial -and -not [IO.File]::Exists($paths.InitialBackupPath)) {
        Write-SGJson $paths.InitialBackupPath $snapshot
    }
    return $path
}

function Save-SGBackupSnapshot {
    param([switch]$IsInitial)
    $lock = Enter-SGWriteLock
    try {
        $warnings = [System.Collections.Generic.List[string]]::new()
        $items = @(Find-SGStartupItems $true $warnings)
        Write-SGSnapshot $items $warnings -IsInitial:$IsInitial
    } finally { $lock.Dispose() }
}

function New-SGResult {
    param([bool]$Success, [string]$Message, [bool]$Changed = $false)
    [pscustomobject]@{ Success = $Success; Message = $Message; Changed = $Changed }
}

function Get-SGApprovedTarget {
    param([bool]$Enable, $Saved)
    if ($null -ne $Saved) {
        if ($null -eq $Saved.RawMeta.ApprovedKind) { return [pscustomobject]@{ Kind = $null; Data = $null } }
        if ($Saved.RawMeta.ApprovedKind -ne 'Binary' -or $Saved.RawMeta.ApprovedData -isnot [string]) {
            throw '快照中的 StartupApproved 数据无法安全恢复。'
        }
        $bytes = [Convert]::FromBase64String($Saved.RawMeta.ApprovedData)
        if (($bytes.Length -eq 0 -or ($bytes[0] -band 1) -eq 0) -ne $Enable) {
            throw '快照中的 StartupApproved 数据与启用状态不一致。'
        }
    } elseif ($Enable) {
        $bytes = [byte[]]@(2,0,0,0,0,0,0,0,0,0,0,0)
    } else {
        $bytes = [byte[]]([byte[]]@(3,0,0,0) + [BitConverter]::GetBytes([DateTime]::UtcNow.ToFileTimeUtc()))
    }
    [pscustomobject]@{ Kind = 'Binary'; Data = $bytes }
}

function Set-SGRunOnceState {
    param($Item, [bool]$Enable)
    $ledger = Get-SGRunOnceLedger
    $path = $Item.Location
    $name = $Item.EntryName
    $id = $Item.Id
    $current = Read-SGRegistryValue $path $name
    if ($Enable) {
        if ($null -ne $current) { throw '同名 RunOnce 值已存在，请重新扫描。' }
        $record = $ledger[$id]
        if ($null -eq $record -or $record.Location -ne $path -or $record.EntryName -ne $name -or
            $record.Command -cne $Item.Command -or $record.ValueKind -ne $Item.RawMeta.ValueKind -or
            ($Item.Scope -eq 'User' -and $record.UserSid -ne (Get-SGUserSid))) {
            throw '找不到匹配的 RunOnce 备份记录。'
        }
        Set-SGRegistryValue $path $name $record.Command $record.ValueKind -Create
        $ledger.Remove($id)
        try { Write-SGJson (Get-SGRunOnceLedgerPath) $ledger }
        catch {
            $written = Read-SGRegistryValue $path $name
            if ($written -and $written.Kind -eq $record.ValueKind -and $written.Data -ceq $record.Command) {
                Set-SGRegistryValue $path $name -Remove
            }
            throw
        }
    } else {
        if ($null -eq $current -or $current.Kind -ne $Item.RawMeta.ValueKind -or $current.Data -cne $Item.Command) {
            throw 'RunOnce 值已发生变化，请重新扫描。'
        }
        $ledger[$id] = @{
            Location = $path; EntryName = $name; Command = $current.Data; ValueKind = $current.Kind
            UserSid = (Get-SGUserSid)
        }
        Write-SGJson (Get-SGRunOnceLedgerPath) $ledger
        $current = Read-SGRegistryValue $path $name
        if ($null -eq $current -or $current.Kind -ne $Item.RawMeta.ValueKind -or $current.Data -cne $Item.Command) {
            throw 'RunOnce 值在备份后发生变化。'
        }
        Set-SGRegistryValue $path $name -Remove
    }
}

function Invoke-SGStateChange {
    param($Item, [bool]$Enable, $Saved, [bool]$ProtectSystemItems, [scriptblock]$BeforeWrite)
    try {
        $raw = $Item.RawMeta
        $approved = $Item.SourceType -in @('RegistryRun','StartupFolder')
        $target = $null
        $uwpState = $null
        $changed = $Item.IsEnabled -ne $Enable
        if ($approved -and $null -ne $Saved) {
            $target = Get-SGApprovedTarget $Enable $Saved
            $changed = $raw.ApprovedKind -ne $target.Kind -or
                ($target.Kind -eq 'Binary' -and $raw.ApprovedData -cne [Convert]::ToBase64String($target.Data))
        }
        if ($Item.SourceType -eq 'UWP') {
            $uwpState = 1
            if ($Enable) { $uwpState = 2 }
            if ($null -ne $Saved) {
                if ($null -eq $Saved.RawMeta.State -or $Saved.RawMeta.State -notin @(0,1,2,3,4) -or
                    (($Saved.RawMeta.State -in @(2,4)) -ne $Enable)) { throw '快照中的 UWP 状态无效。' }
                $uwpState = [int]$Saved.RawMeta.State
                $changed = [int]$raw.State -ne $uwpState
            }
        }
        if (-not $changed) { return (New-SGResult $true '状态已符合要求') }
        if ($Item.RequiresAdmin -and -not (Test-SGAdmin)) { return (New-SGResult $false '需要管理员权限') }
        if ($Item.IsSystemProtected -and $ProtectSystemItems) { return (New-SGResult $false '系统保护项，禁止修改') }
        if ($approved -and $null -ne $raw.ApprovedKind -and $raw.ApprovedKind -ne 'Binary') {
            return (New-SGResult $false 'StartupApproved 值类型异常')
        }
        if ($Item.SourceType -eq 'UWP' -and
            ($raw.State -notin @(0,1,2) -or $uwpState -in @(3,4))) {
            return (New-SGResult $false 'UWP 状态受策略锁定或无法识别')
        }

        $null = & $BeforeWrite
        switch ($Item.SourceType) {
            { $_ -in @('RegistryRun','StartupFolder') } {
                $live = @{}
                $null = Get-SGApprovedState $raw.ApprovedKeyPath $raw.ApprovedValueName $live
                if ($live.ApprovedKind -ne $raw.ApprovedKind -or $live.ApprovedData -cne $raw.ApprovedData) {
                    throw 'StartupApproved 值已发生变化，请重新扫描。'
                }
                if ($_ -eq 'RegistryRun') {
                    $entry = Read-SGRegistryValue $Item.Location $Item.EntryName
                    if (-not $entry -or $entry.Kind -ne $raw.ValueKind -or $entry.Data -cne $Item.Command) {
                        throw 'Run 值已发生变化，请重新扫描。'
                    }
                } elseif (-not [IO.File]::Exists($raw.FilePath)) { throw '启动文件已不存在。' }
                if ($null -eq $target) { $target = Get-SGApprovedTarget $Enable $null }
                if ($null -eq $target.Kind) {
                    Set-SGRegistryValue $raw.ApprovedKeyPath $raw.ApprovedValueName -Remove
                } else {
                    Set-SGRegistryValue $raw.ApprovedKeyPath $raw.ApprovedValueName $target.Data 'Binary' -Create
                }
            }
            'RegistryRunOnce' { Set-SGRunOnceState $Item $Enable }
            'ScheduledTask' {
                $parameters = @{ TaskPath = $raw.TaskPath; TaskName = $raw.TaskName; ErrorAction = 'Stop' }
                if ($Enable) { $null = Enable-ScheduledTask @parameters }
                else { $null = Disable-ScheduledTask @parameters }
            }
            'UWP' {
                $live = Read-SGRegistryValue $raw.UwpKeyPath 'State'
                if (-not $live -or $live.Kind -ne 'DWord' -or $live.Data -ne $raw.State) {
                    throw 'UWP 状态已发生变化，请重新扫描。'
                }
                Set-SGRegistryValue $raw.UwpKeyPath 'State' ([int]$uwpState) 'DWord'
            }
            default { throw "不支持的自启来源：$($Item.SourceType)" }
        }
        Write-SGLog ('{0} Enable={1}' -f $Item.Id, $Enable) ACTION
        return (New-SGResult $true '已更新启动状态' $true)
    } catch {
        Write-SGLog ('{0}：{1}' -f $Item.Id, $_.Exception.Message) ERROR
        return (New-SGResult $false $_.Exception.Message)
    }
}

function Set-SGStartupItemState {
    param([Parameter(Mandatory)][pscustomobject]$Item,
          [Parameter(Mandatory)][bool]$Enable)
    $lock = $null
    try {
        if ($Item.RequiresAdmin -and -not (Test-SGAdmin)) { return (New-SGResult $false '需要管理员权限') }
        $lock = Enter-SGWriteLock
        $warnings = [System.Collections.Generic.List[string]]::new()
        $items = @(Find-SGStartupItems $true $warnings)
        $current = $items | Where-Object { $_.Id -eq $Item.Id } | Select-Object -First 1
        if (-not $current) { return (New-SGResult $false '启动项不存在或不可读取，请重新扫描') }
        if ($current.Command -cne $Item.Command) { return (New-SGResult $false '启动项命令已变化，请重新扫描') }
        $settings = Get-SGSettings
        $beforeWrite = {
            if (-not [IO.File]::Exists((Get-SGPaths).InitialBackupPath)) {
                $null = Write-SGSnapshot $items $warnings -IsInitial
            }
        }
        Invoke-SGStateChange $current $Enable $null $settings.ProtectSystemItems $beforeWrite
    } catch {
        Write-SGLog $_.Exception.Message ERROR
        New-SGResult $false $_.Exception.Message
    } finally { if ($null -ne $lock) { $lock.Dispose() } }
}

function Restore-SGFromBackup {
    param([string]$BackupPath)
    $lock = $null
    $undoPath = $null
    $errorMessage = $null
    $details = [System.Collections.Generic.List[object]]::new()
    $scanWarnings = @()
    try {
        $lock = Enter-SGWriteLock
        if (-not $BackupPath) { $BackupPath = (Get-SGPaths).InitialBackupPath }
        $BackupPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BackupPath)
        $saved = Read-SGJson $BackupPath $null
        if ($null -eq $saved) { throw "备份文件不存在：$BackupPath" }
        if ($saved.Version -ne 1 -or $saved.Items -isnot [array]) { throw '备份格式无效。' }
        if ($saved.ComputerName -ne [Environment]::MachineName -or $saved.UserSid -ne (Get-SGUserSid)) {
            throw '备份的计算机或用户与当前会话不匹配。'
        }
        $seen = @{}
        foreach ($entry in $saved.Items) {
            if (-not $entry.Id -or $entry.IsEnabled -isnot [bool] -or $seen.ContainsKey([string]$entry.Id)) {
                throw '备份包含无效或重复的启动项。'
            }
            $seen[$entry.Id] = $true
        }

        $settings = Get-SGSettings
        $warnings = [System.Collections.Generic.List[string]]::new()
        $items = @(Find-SGStartupItems $true $warnings)
        $scanWarnings = @($saved.ScanWarnings) + $warnings.ToArray()
        $currentById = @{}
        foreach ($item in $items) { $currentById[$item.Id] = $item }
        $operation = @{ BackupPath = $null }
        $beforeWrite = {
            if (-not $operation.BackupPath) {
                $operation.BackupPath = Write-SGSnapshot $items $warnings -IsInitial
            }
        }
        foreach ($entry in $saved.Items) {
            $current = $currentById[[string]$entry.Id]
            if (-not $current) {
                $result = New-SGResult $false '启动项不存在或不可读取'
            } elseif ($entry.SourceType -ne $current.SourceType -or $entry.Command -cne $current.Command -or
                ($current.SourceType -eq 'RegistryRunOnce' -and $entry.RawMeta.ValueKind -ne $current.RawMeta.ValueKind)) {
                $result = New-SGResult $false '启动项定义已变化'
            } else {
                $result = Invoke-SGStateChange $current $entry.IsEnabled $entry $settings.ProtectSystemItems $beforeWrite
            }
            $details.Add([pscustomobject]@{
                Id = $entry.Id; Success = $result.Success; Changed = $result.Changed; Message = $result.Message
            })
        }
        $undoPath = $operation.BackupPath
    } catch {
        $errorMessage = $_.Exception.Message
        Write-SGLog $errorMessage ERROR
    } finally { if ($null -ne $lock) { $lock.Dispose() } }

    $results = $details.ToArray()
    $failed = @($results | Where-Object { -not $_.Success }).Count
    [pscustomobject]@{
        Success = ($null -eq $errorMessage -and $failed -eq 0 -and @($scanWarnings | Where-Object { $_ }).Count -eq 0)
        Message = $errorMessage; BackupPath = $BackupPath; UndoSnapshotPath = $undoPath
        Total = $results.Length; Failed = $failed
        Changed = @($results | Where-Object { $_.Changed }).Count
        Unchanged = @($results | Where-Object { $_.Success -and -not $_.Changed }).Count
        ScanWarnings = @($scanWarnings | Where-Object { $_ }); Results = $results
    }
}