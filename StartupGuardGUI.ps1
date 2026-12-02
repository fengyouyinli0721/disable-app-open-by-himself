#requires -Version 5.1

if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    $powershellExe = Join-Path $PSHOME 'powershell.exe'
    Start-Process -FilePath $powershellExe -ArgumentList @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-WindowStyle', 'Hidden',
        '-STA',
        '-File', "`"$PSCommandPath`""
    ) | Out-Null
    exit
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

if (-not ('StartupGuard.StartupItemRow' -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.CompilerServices;

namespace StartupGuard
{
    public class StartupItemRow : INotifyPropertyChanged
    {
        private bool _isAllowed;
        private bool _isEnabled;

        public string Id { get; set; }
        public string Name { get; set; }
        public string DisplayName { get; set; }
        public string SourceType { get; set; }
        public string SourceLabel { get; set; }
        public string Scope { get; set; }
        public string Location { get; set; }
        public string EntryName { get; set; }
        public string Command { get; set; }
        public string ExecutablePath { get; set; }
        public string Publisher { get; set; }
        public string Description { get; set; }
        public string StateText { get; set; }
        public bool IsSystemProtected { get; set; }
        public string RiskBadge { get; set; }
        public bool RequiresAdmin { get; set; }
        public object RawMeta { get; set; }
        public object OriginalItem { get; set; }

        public bool IsEnabled
        {
            get { return _isEnabled; }
            set
            {
                if (_isEnabled != value)
                {
                    _isEnabled = value;
                    OnPropertyChanged();
                }
            }
        }

        public bool IsAllowed
        {
            get { return _isAllowed; }
            set
            {
                if (_isAllowed != value)
                {
                    _isAllowed = value;
                    OnPropertyChanged();
                }
            }
        }

        public event PropertyChangedEventHandler PropertyChanged;

        private void OnPropertyChanged([CallerMemberName] string propertyName = null)
        {
            var handler = PropertyChanged;
            if (handler != null)
                handler(this, new PropertyChangedEventArgs(propertyName));
        }
    }
}
"@
}

$ErrorActionPreference = 'Stop'

$corePath = Join-Path $PSScriptRoot 'StartupCore.ps1'
$script:guardPath = Join-Path $PSScriptRoot 'StartupGuard.ps1'

if (-not (Test-Path -LiteralPath $corePath)) {
    [System.Windows.MessageBox]::Show("找不到依赖文件：`n$corePath", 'StartupGuard', 'OK', 'Error') | Out-Null
    exit 1
}

. $corePath

try {
    $script:SGPaths = Get-SGPaths
    $script:Settings = Get-SGSettings
    $script:IsAdmin = [bool](Test-SGAdmin)
    $script:Items = New-Object 'System.Collections.ObjectModel.ObservableCollection[StartupGuard.StartupItemRow]'
    $script:VisibleItems = New-Object 'System.Collections.ObjectModel.ObservableCollection[StartupGuard.StartupItemRow]'
    $script:SuppressRowEvents = $false
    $script:HasExistingWhitelist = Test-Path -LiteralPath $script:SGPaths.WhitelistPath
    $script:Whitelist = Get-SGWhitelist
} catch {
    [System.Windows.MessageBox]::Show("初始化失败：`n$($_.Exception.Message)", 'StartupGuard', 'OK', 'Error') | Out-Null
    exit 1
}

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="StartupGuard · 开机自启白名单拦截器"
        Width="1160" Height="740" MinWidth="960" MinHeight="620"
        WindowStartupLocation="CenterScreen"
        FontFamily="Microsoft YaHei UI"
        Background="#F4F7FB">
    <Window.Resources>
        <Style TargetType="Button">
            <Setter Property="Padding" Value="12,7"/>
            <Setter Property="Margin" Value="4,3"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Background" Value="#E8EDF5"/>
            <Setter Property="Foreground" Value="#26364A"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="FontSize" Value="12"/>
        </Style>
        <Style TargetType="TextBox">
            <Setter Property="Padding" Value="9,6"/>
            <Setter Property="Margin" Value="4,3"/>
            <Setter Property="BorderBrush" Value="#D5DDE8"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Background" Value="White"/>
        </Style>
        <Style TargetType="ComboBox">
            <Setter Property="Padding" Value="7,5"/>
            <Setter Property="Margin" Value="4,3"/>
            <Setter Property="MinWidth" Value="145"/>
        </Style>
        <Style TargetType="DataGrid">
            <Setter Property="Background" Value="White"/>
            <Setter Property="BorderBrush" Value="#DDE4ED"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="GridLinesVisibility" Value="Horizontal"/>
            <Setter Property="HeadersVisibility" Value="Column"/>
            <Setter Property="CanUserAddRows" Value="False"/>
            <Setter Property="AutoGenerateColumns" Value="False"/>
            <Setter Property="SelectionMode" Value="Single"/>
            <Setter Property="SelectionUnit" Value="FullRow"/>
            <Setter Property="RowHeight" Value="34"/>
            <Setter Property="AlternationCount" Value="2"/>
        </Style>
        <Style TargetType="DataGridColumnHeader">
            <Setter Property="Background" Value="#F0F4F9"/>
            <Setter Property="Foreground" Value="#42536A"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Padding" Value="8,7"/>
            <Setter Property="BorderBrush" Value="#E1E7EF"/>
        </Style>
    </Window.Resources>
    <Grid Margin="18">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <Grid Grid.Row="0" Margin="0,0,0,8">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel>
                <TextBlock Text="StartupGuard · 开机自启白名单拦截器（稳妥模式）"
                           FontSize="21" FontWeight="SemiBold" Foreground="#203047"/>
                <TextBlock Text="扫描并管理本机自启动项；白名单中的项目允许启动，其余项目按设置进行拦截。"
                           Margin="0,3,0,0" Foreground="#68788D" FontSize="12"/>
            </StackPanel>
            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                <Border x:Name="AdminBadge" CornerRadius="12" Padding="10,6" Margin="4" Background="#FFF1D6">
                    <TextBlock x:Name="AdminText" FontSize="11" Foreground="#865B0A"/>
                </Border>
                <Button x:Name="ElevateButton" Content="以管理员重启" Background="#E7EDF5"/>
            </StackPanel>
        </Grid>

        <Border Grid.Row="1" x:Name="FirstUseBanner" Visibility="Collapsed"
                Background="#EAF4FF" BorderBrush="#C7DFF8" BorderThickness="1"
                CornerRadius="6" Padding="10,8" Margin="0,0,0,8">
            <TextBlock Text="首次使用：已默认勾选系统保护项；请在下方勾选你允许开机自启的软件，然后点击【保存白名单并执行拦截】。"
                       Foreground="#285A87" TextWrapping="Wrap"/>
        </Border>

        <DockPanel Grid.Row="2" LastChildFill="True" Margin="0,0,0,8">
            <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                <Border x:Name="GuardBadge" CornerRadius="12" Padding="10,6" Margin="4" Background="#E6EBF1">
                    <TextBlock x:Name="GuardText" Text="开机抢跑守护：检查中" FontSize="11" Foreground="#576579"/>
                </Border>
                <TextBlock x:Name="StatsText" VerticalAlignment="Center" Margin="8,0,0,0"
                           Foreground="#405168" FontWeight="SemiBold"/>
            </StackPanel>
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <TextBox x:Name="SearchBox" Width="190" ToolTip="搜索名称、厂商、命令或位置"/>
                <ComboBox x:Name="SourceFilter" SelectedIndex="0">
                    <ComboBoxItem Content="全部来源"/>
                    <ComboBoxItem Content="注册表(用户)"/>
                    <ComboBoxItem Content="注册表(系统)"/>
                    <ComboBoxItem Content="启动文件夹"/>
                    <ComboBoxItem Content="计划任务"/>
                    <ComboBoxItem Content="微软商店(UWP)"/>
                </ComboBox>
                <ComboBox x:Name="StateFilter" SelectedIndex="0">
                    <ComboBoxItem Content="全部状态"/>
                    <ComboBoxItem Content="仅看已启用"/>
                    <ComboBoxItem Content="仅看已禁用"/>
                    <ComboBoxItem Content="仅看白名单"/>
                    <ComboBoxItem Content="仅看非白名单"/>
                </ComboBox>
                <CheckBox x:Name="ShowSystemTasks" Content="显示 Windows 系统内置计划任务"
                          VerticalAlignment="Center" Margin="8,0"/>
                <CheckBox x:Name="ProtectSystem" Content="保护系统关键组件（防误禁）"
                          VerticalAlignment="Center" Margin="8,0" IsChecked="True"/>
                <Button x:Name="RefreshButton" Content="重新扫描" Background="#E5EDF7"/>
            </StackPanel>
        </DockPanel>

        <DataGrid x:Name="ItemsGrid" Grid.Row="3" ItemsSource="{Binding}" Margin="0,0,0,8">
            <DataGrid.Columns>
                <DataGridTemplateColumn Header="白名单(放行)" Width="98" SortMemberPath="IsAllowed">
                    <DataGridTemplateColumn.CellTemplate>
                        <DataTemplate>
                            <CheckBox IsChecked="{Binding IsAllowed, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}"
                                      HorizontalAlignment="Center" VerticalAlignment="Center" Cursor="Hand"/>
                        </DataTemplate>
                    </DataGridTemplateColumn.CellTemplate>
                </DataGridTemplateColumn>
                <DataGridTextColumn Header="软件 / 启动项名称" Binding="{Binding DisplayName}" Width="180" IsReadOnly="True"/>
                <DataGridTextColumn Header="当前状态" Binding="{Binding StateText}" Width="82" IsReadOnly="True">
                    <DataGridTextColumn.ElementStyle>
                        <Style TargetType="TextBlock">
                            <Setter Property="VerticalAlignment" Value="Center"/>
                            <Setter Property="FontWeight" Value="SemiBold"/>
                            <Style.Triggers>
                                <DataTrigger Binding="{Binding IsEnabled}" Value="True">
                                    <Setter Property="Foreground" Value="#147A4B"/>
                                </DataTrigger>
                                <DataTrigger Binding="{Binding IsEnabled}" Value="False">
                                    <Setter Property="Foreground" Value="#8A96A8"/>
                                </DataTrigger>
                            </Style.Triggers>
                        </Style>
                    </DataGridTextColumn.ElementStyle>
                </DataGridTextColumn>
                <DataGridTextColumn Header="来源类型" Binding="{Binding SourceLabel}" Width="105" IsReadOnly="True"/>
                <DataGridTextColumn Header="厂商 / 签名" Binding="{Binding Publisher}" Width="140" IsReadOnly="True"/>
                <DataGridTextColumn Header="分类提示" Binding="{Binding RiskBadge}" Width="118" IsReadOnly="True"/>
                <DataGridTextColumn Header="启动命令 / 路径" Binding="{Binding Command}" Width="*" IsReadOnly="True"/>
            </DataGrid.Columns>
        </DataGrid>

        <Border Grid.Row="4" Background="White" BorderBrush="#DDE4ED" BorderThickness="1"
                CornerRadius="5" Padding="9" Margin="0,0,0,8">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel>
                    <TextBlock x:Name="DetailTitle" Text="选中项详情" FontWeight="SemiBold" Foreground="#33445B"/>
                    <TextBlock x:Name="DetailLocation" Text="位置：" Margin="0,3,0,0" Foreground="#65758A" TextTrimming="CharacterEllipsis"/>
                    <TextBlock x:Name="DetailCommand" Text="命令：" Foreground="#65758A" TextTrimming="CharacterEllipsis"/>
                    <TextBlock x:Name="DetailExe" Text="可执行文件：" Foreground="#65758A" TextTrimming="CharacterEllipsis"/>
                    <TextBlock x:Name="DetailPublisher" Text="厂商：" Foreground="#65758A" TextTrimming="CharacterEllipsis"/>
                    <TextBlock x:Name="DetailAdmin" Text="管理员权限：" Foreground="#65758A"/>
                </StackPanel>
                <Button x:Name="OpenLocationButton" Grid.Column="1" Content="打开文件所在位置"
                        VerticalAlignment="Center" IsEnabled="False"/>
            </Grid>
        </Border>

        <DockPanel Grid.Row="5">
            <StackPanel DockPanel.Dock="Left" Orientation="Horizontal">
                <Button x:Name="SelectEnabledButton" Content="全选当前已启用"/>
                <Button x:Name="KeepProtectedButton" Content="仅保留系统保护项"/>
            </StackPanel>
            <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" HorizontalAlignment="Right">
                <Button x:Name="PreviewButton" Content="模拟预览"/>
                <Button x:Name="ApplyButton" Content="保存白名单并执行拦截"
                        Background="#1676D2" Foreground="White" FontWeight="SemiBold"/>
                <Button x:Name="GuardButton" Content="开启开机抢跑守护"
                        Background="#169B75" Foreground="White"/>
                <Button x:Name="RestoreButton" Content="一键恢复初始状态"/>
                <Button x:Name="LogsButton" Content="查看日志"/>
            </StackPanel>
        </DockPanel>
    </Grid>
</Window>
'@

try {
    [xml]$xml = $xaml
    $reader = New-Object System.Xml.XmlNodeReader $xml
    $script:Window = [System.Windows.Markup.XamlReader]::Load($reader)
} catch {
    [System.Windows.MessageBox]::Show("界面加载失败：`n$($_.Exception.Message)", 'StartupGuard', 'OK', 'Error') | Out-Null
    exit 1
}

$names = @(
    'AdminBadge','AdminText','ElevateButton','FirstUseBanner','GuardBadge','GuardText',
    'StatsText','SearchBox','SourceFilter','StateFilter','ShowSystemTasks','ProtectSystem',
    'RefreshButton','ItemsGrid','DetailTitle','DetailLocation','DetailCommand','DetailExe',
    'DetailPublisher','DetailAdmin','OpenLocationButton','SelectEnabledButton',
    'KeepProtectedButton','PreviewButton','ApplyButton','GuardButton','RestoreButton','LogsButton'
)
foreach ($name in $names) {
    Set-Variable -Scope Script -Name $name -Value $script:Window.FindName($name)
}
$script:ItemsGrid.ItemsSource = $script:VisibleItems

function Show-SGError {
    param([string]$Message)
    [System.Windows.MessageBox]::Show($Message, 'StartupGuard', 'OK', 'Error') | Out-Null
}

function Update-SGStats {
    $total = $script:Items.Count
    $enabled = @($script:Items | Where-Object { $_.IsEnabled }).Count
    $allowed = @($script:Items | Where-Object { $_.IsAllowed }).Count
    $disabled = $total - $enabled
    $script:StatsText.Text = "总计 $total 项 | 已启用 $enabled | 白名单 $allowed | 已禁用 $disabled"
}

function Update-SGDetails {
    $row = $script:ItemsGrid.SelectedItem
    if ($null -eq $row) {
        $script:DetailTitle.Text = '选中项详情'
        $script:DetailLocation.Text = '位置：'
        $script:DetailCommand.Text = '命令：'
        $script:DetailExe.Text = '可执行文件：'
        $script:DetailPublisher.Text = '厂商：'
        $script:DetailAdmin.Text = '管理员权限：'
        $script:OpenLocationButton.IsEnabled = $false
        return
    }
    $script:DetailTitle.Text = "选中项详情：$($row.DisplayName)"
    $script:DetailLocation.Text = "位置：$($row.Location)"
    $script:DetailCommand.Text = "命令：$($row.Command)"
    $script:DetailExe.Text = "可执行文件：$($row.ExecutablePath)"
    $script:DetailPublisher.Text = "厂商：$($row.Publisher)"
    $script:DetailAdmin.Text = if ($row.RequiresAdmin) { '管理员权限：此项操作可能需要管理员权限' } else { '管理员权限：通常不需要' }
    $script:OpenLocationButton.IsEnabled = -not [string]::IsNullOrWhiteSpace($row.ExecutablePath)
}

function Update-SGFilter {
    $script:VisibleItems.Clear()
    $search = [string]$script:SearchBox.Text
    $source = if ($script:SourceFilter.SelectedItem) { [string]$script:SourceFilter.SelectedItem.Content } else { '全部来源' }
    $state = if ($script:StateFilter.SelectedItem) { [string]$script:StateFilter.SelectedItem.Content } else { '全部状态' }

    foreach ($row in $script:Items) {
        $haystack = @($row.DisplayName,$row.Name,$row.Publisher,$row.Command,$row.Location) -join "`n"
        if ($search -and $haystack.IndexOf($search, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }

        if ($source -and $source -ne '全部来源') {
            $label = [string]$row.SourceLabel
            $type = [string]$row.SourceType
            $match = $false
            switch ($source) {
                '注册表(用户)' { $match = ($label -match '注册表.*用户|用户.*注册表') -or (($type -match 'Registry') -and ($row.Scope -match 'User|用户')) }
                '注册表(系统)' { $match = ($label -match '注册表.*系统|系统.*注册表') -or (($type -match 'Registry') -and ($row.Scope -match 'Machine|System|系统')) }
                '启动文件夹'   { $match = ($label -match '启动文件夹') -or ($type -match 'StartupFolder') }
                '计划任务'     { $match = ($label -match '计划任务') -or ($type -match 'Task') }
                '微软商店(UWP)' { $match = ($label -match 'UWP|商店') -or ($type -match 'UWP|Appx') }
            }
            if (-not $match) { continue }
        }

        switch ($state) {
            '仅看已启用' { if (-not $row.IsEnabled) { continue } }
            '仅看已禁用' { if ($row.IsEnabled) { continue } }
            '仅看白名单' { if (-not $row.IsAllowed) { continue } }
            '仅看非白名单' { if ($row.IsAllowed) { continue } }
        }
        $script:VisibleItems.Add($row)
    }
}

function Update-SGGuardStatus {
    try {
        if (-not (Test-Path -LiteralPath $script:guardPath)) {
            $script:GuardText.Text = '开机抢跑守护：不可用（缺少 StartupGuard.ps1）'
            $script:GuardBadge.Background = [System.Windows.Media.Brushes]::LightGray
            $script:GuardButton.IsEnabled = $false
            return
        }
        $statusObj = & $script:guardPath -Mode Status
        $bootInstalled = [bool]($statusObj -and $statusObj.BootMachine -and $statusObj.BootMachine.Installed)
        $logonInstalled = [bool]($statusObj -and $statusObj.LogonUser -and $statusObj.LogonUser.Installed)
        if ($bootInstalled -and $logonInstalled) {
            $script:GuardText.Text = '开机抢跑守护：已开启（开机+登录双层）'
            $script:GuardText.Foreground = [System.Windows.Media.Brushes]::DarkGreen
            $script:GuardBadge.Background = [System.Windows.Media.Brushes]::LightGreen
            $script:GuardButton.Content = '关闭开机抢跑守护'
            $script:GuardButton.Background = [System.Windows.Media.Brushes]::IndianRed
        } elseif ($bootInstalled -or $logonInstalled) {
            $script:GuardText.Text = '开机抢跑守护：部分开启'
            $script:GuardText.Foreground = [System.Windows.Media.Brushes]::DarkGoldenrod
            $script:GuardBadge.Background = [System.Windows.Media.Brushes]::LightGoldenrodYellow
            $script:GuardButton.Content = '关闭开机抢跑守护'
            $script:GuardButton.Background = [System.Windows.Media.Brushes]::IndianRed
        } else {
            $script:GuardText.Text = '开机抢跑守护：未开启'
            $script:GuardText.Foreground = [System.Windows.Media.Brushes]::DimGray
            $script:GuardBadge.Background = [System.Windows.Media.Brushes]::LightGray
            $script:GuardButton.Content = '开启开机抢跑守护'
            $script:GuardButton.Background = [System.Windows.Media.Brushes]::SeaGreen
        }
    } catch {
        $script:GuardText.Text = '开机抢跑守护：状态未知'
        $script:GuardBadge.Background = [System.Windows.Media.Brushes]::LightGray
    }
}

function ConvertTo-SGRow {
    param($Item, [bool]$Allowed)
    $row = New-Object StartupGuard.StartupItemRow
    $row.Id = [string]$Item.Id
    $row.Name = [string]$Item.Name
    $row.DisplayName = [string]$Item.DisplayName
    $row.SourceType = [string]$Item.SourceType
    $row.SourceLabel = [string]$Item.SourceLabel
    $row.Scope = [string]$Item.Scope
    $row.Location = [string]$Item.Location
    $row.EntryName = [string]$Item.EntryName
    $row.Command = [string]$Item.Command
    $row.ExecutablePath = [string]$Item.ExecutablePath
    $row.Publisher = [string]$Item.Publisher
    $row.Description = [string]$Item.Description
    $row.IsEnabled = [bool]$Item.IsEnabled
    $row.StateText = [string]$Item.StateText
    $row.IsSystemProtected = [bool]$Item.IsSystemProtected
    $row.RiskBadge = [string]$Item.RiskBadge
    $row.RequiresAdmin = [bool]$Item.RequiresAdmin
    $row.RawMeta = $Item.RawMeta
    $row.OriginalItem = $Item
    $row.IsAllowed = $Allowed
    return $row
}

function Invoke-SGScan {
    try {
        $script:SuppressRowEvents = $true
        $script:Items.Clear()
        $script:VisibleItems.Clear()
        $saved = Get-SGWhitelist
        $allowedIds = @()
        if ($saved -and $saved.AllowedIds) { $allowedIds = @($saved.AllowedIds) }
        $items = @(Get-SGAllStartupItems -IncludeSystemTasks:([bool]$script:ShowSystemTasks.IsChecked))

        foreach ($item in $items) {
            $isAllowed = $false
            if ($script:HasExistingWhitelist) {
                $isAllowed = $allowedIds -contains [string]$item.Id
            } else {
                $isAllowed = [bool]$item.IsSystemProtected
            }

            $row = ConvertTo-SGRow -Item $item -Allowed $isAllowed
            $row.add_PropertyChanged({
                param($sender, $eventArgs)
                if ($eventArgs.PropertyName -eq 'IsAllowed' -and -not $script:SuppressRowEvents) {
                    Update-SGStats
                    $curState = if ($script:StateFilter.SelectedItem) { [string]$script:StateFilter.SelectedItem.Content } else { '' }
                    if ($curState -in @('仅看白名单', '仅看非白名单')) {
                        $script:Window.Dispatcher.BeginInvoke([Action]{ Update-SGFilter }) | Out-Null
                    }
                }
            })
            $script:Items.Add($row)
        }

        foreach ($row in $script:Items) { $script:VisibleItems.Add($row) }
        $script:FirstUseBanner.Visibility = if ($script:HasExistingWhitelist) { 'Collapsed' } else { 'Visible' }
        $script:Settings = Get-SGSettings
        $script:ProtectSystem.IsChecked = [bool]$script:Settings.ProtectSystemItems
        Update-SGStats
        Update-SGFilter
        Update-SGDetails
        Update-SGGuardStatus
    } catch {
        Show-SGError "扫描失败：`n$($_.Exception.Message)"
    } finally {
        $script:SuppressRowEvents = $false
    }
}

function Save-SGCurrentWhitelist {
    $allowed = @($script:Items | Where-Object { $_.IsAllowed } | ForEach-Object { $_.Id })
    $meta = @{}
    foreach ($row in $script:Items) {
        if ($row.IsAllowed) {
            $meta[$row.Id] = @{
                Name = $row.Name
                DisplayName = $row.DisplayName
                SourceType = $row.SourceType
                SourceLabel = $row.SourceLabel
                Location = $row.Location
                Command = $row.Command
            }
        }
    }
    $obj = [pscustomobject]@{
        Version = 1
        UpdatedAt = (Get-Date).ToString('o')
        AllowedIds = [string[]]$allowed
        ItemsMeta = $meta
    }
    Save-SGWhitelist -WhitelistObj $obj
    $settings = Get-SGSettings
    $settings.ProtectSystemItems = [bool]$script:ProtectSystem.IsChecked
    Save-SGSettings -SettingsObj $settings
    $script:HasExistingWhitelist = $true
    $script:FirstUseBanner.Visibility = 'Collapsed'
}

function Invoke-SGGuardScript {
    param([string]$Mode)
    if (-not (Test-Path -LiteralPath $script:guardPath)) {
        Show-SGError "找不到依赖文件：`n$script:guardPath"
        return
    }
    try {
        $res = & $script:guardPath -Mode $Mode
        if ($Mode -eq 'InstallTasks') {
            if ($res -and $res.Success) {
                [System.Windows.MessageBox]::Show(
                    "开机抢跑防复活守护已开启！`n`n- 系统启动层 (StartupGuard_BootMachine)：已安装（登录前以 SYSTEM 最高权限拦截）`n- 用户登录与定时防复活层 (StartupGuard_LogonUser)：已安装（登录时 + 每 20 分钟静默巡检）",
                    'StartupGuard', 'OK', 'Information'
                ) | Out-Null
            } else {
                $err = if ($res -and $res.Error) { [string]$res.Error } else { '计划任务安装未成功，请确认管理员权限。' }
                Show-SGError "开启守护失败：`n$err"
            }
        } elseif ($Mode -eq 'UninstallTasks') {
            $rem = if ($res -and $res.Removed) { ($res.Removed -join ', ') } else { '无' }
            [System.Windows.MessageBox]::Show("已关闭开机抢跑守护。`n已卸载计划任务：$rem", 'StartupGuard', 'OK', 'Information') | Out-Null
        } else {
            [System.Windows.MessageBox]::Show('操作已完成。', 'StartupGuard', 'OK', 'Information') | Out-Null
        }
    } catch {
        Show-SGError "操作失败：`n$($_.Exception.Message)"
    }
    Update-SGGuardStatus
}

function Start-SGElevatedGuard {
    param([string]$Mode)
    $powershellExe = Join-Path $PSHOME 'powershell.exe'
    $args = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script:guardPath`" -Mode $Mode -Silent"
    try {
        $proc = Start-Process -FilePath $powershellExe -ArgumentList $args -Verb RunAs -Wait -PassThru
        Update-SGGuardStatus
        if ($proc.ExitCode -eq 0) {
            [System.Windows.MessageBox]::Show('管理员权限操作已完成，状态已刷新。', 'StartupGuard', 'OK', 'Information') | Out-Null
        } else {
            Show-SGError "管理员权限操作退出码：$($proc.ExitCode)，请查看日志。"
        }
    } catch {
        Show-SGError "无法启动管理员权限操作：`n$($_.Exception.Message)"
    }
}

$script:Window.add_Loaded({
    $script:AdminText.Text = if ($script:IsAdmin) { '管理员权限' } else { '普通用户（部分系统项/计划任务需提权）' }
    if ($script:IsAdmin) {
        $script:AdminBadge.Background = [System.Windows.Media.Brushes]::LightGreen
        $script:AdminText.Foreground = [System.Windows.Media.Brushes]::DarkGreen
        $script:ElevateButton.Visibility = 'Collapsed'
    } else {
        $script:AdminBadge.Background = [System.Windows.Media.Brushes]::LightGoldenrodYellow
        $script:AdminText.Foreground = [System.Windows.Media.Brushes]::DarkGoldenrod
    }
    Invoke-SGScan
})

$script:SearchBox.add_TextChanged({ Update-SGFilter })
$script:SourceFilter.add_SelectionChanged({ Update-SGFilter })
$script:StateFilter.add_SelectionChanged({ Update-SGFilter })
$script:ItemsGrid.add_SelectionChanged({ Update-SGDetails })

$script:RefreshButton.add_Click({ Invoke-SGScan })

$script:ShowSystemTasks.add_Click({
    Invoke-SGScan
})

$script:ProtectSystem.add_Click({
    try {
        $settings = Get-SGSettings
        $settings.ProtectSystemItems = [bool]$script:ProtectSystem.IsChecked
        Save-SGSettings -Settings $settings
    } catch {
        Show-SGError "保存设置失败：`n$($_.Exception.Message)"
    }
})

$script:ElevateButton.add_Click({
    $powershellExe = Join-Path $PSHOME 'powershell.exe'
    try {
        Start-Process -FilePath $powershellExe -ArgumentList @(
            '-NoProfile','-ExecutionPolicy','Bypass','-STA','-File',"`"$PSCommandPath`""
        ) -Verb RunAs | Out-Null
        $script:Window.Close()
    } catch {
        Show-SGError "无法以管理员身份重启：`n$($_.Exception.Message)"
    }
})

$script:SelectEnabledButton.add_Click({
    foreach ($row in $script:Items) {
        if ($row.IsEnabled) { $row.IsAllowed = $true }
    }
    Update-SGStats
    Update-SGFilter
})

$script:KeepProtectedButton.add_Click({
    foreach ($row in $script:Items) {
        $row.IsAllowed = [bool]$row.IsSystemProtected
    }
    Update-SGStats
    Update-SGFilter
})

$script:OpenLocationButton.add_Click({
    $row = $script:ItemsGrid.SelectedItem
    if ($null -eq $row -or [string]::IsNullOrWhiteSpace($row.ExecutablePath)) { return }
    $path = [Environment]::ExpandEnvironmentVariables([string]$row.ExecutablePath)
    if (Test-Path -LiteralPath $path -PathType Container) {
        Start-Process explorer.exe -ArgumentList "`"$path`""
    } else {
        Start-Process explorer.exe -ArgumentList "/select,`"$path`""
    }
})

$script:PreviewButton.add_Click({
    try {
        $protectOn = [bool]$script:ProtectSystem.IsChecked
        $lines = New-Object 'System.Collections.Generic.List[string]'
        $disable = @($script:Items | Where-Object { -not $_.IsAllowed -and $_.IsEnabled -and -not ($protectOn -and $_.IsSystemProtected) -and (-not $_.RequiresAdmin -or $script:IsAdmin) })
        $enable = @($script:Items | Where-Object { $_.IsAllowed -and -not $_.IsEnabled -and (-not $_.RequiresAdmin -or $script:IsAdmin) })
        $protSkip = @($script:Items | Where-Object { -not $_.IsAllowed -and $_.IsEnabled -and $protectOn -and $_.IsSystemProtected })
        $adminSkip = @($script:Items | Where-Object { (($_.IsAllowed -and -not $_.IsEnabled) -or (-not $_.IsAllowed -and $_.IsEnabled -and -not ($protectOn -and $_.IsSystemProtected))) -and $_.RequiresAdmin -and -not $script:IsAdmin })

        $lines.Add("【模拟预览 - 尚未修改任何系统设置】")
        $lines.Add("")
        $lines.Add("将禁用 $($disable.Count) 项：")
        if ($disable.Count -eq 0) { $lines.Add('  （无）') }
        foreach ($row in ($disable | Select-Object -First 25)) { $lines.Add("  - $($row.DisplayName) [$($row.SourceLabel)]") }
        if ($disable.Count -gt 25) { $lines.Add("  ... 其余 $($disable.Count - 25) 项省略") }

        $lines.Add('')
        $lines.Add("将放行/启用 $($enable.Count) 项：")
        if ($enable.Count -eq 0) { $lines.Add('  （无）') }
        foreach ($row in ($enable | Select-Object -First 20)) { $lines.Add("  + $($row.DisplayName) [$($row.SourceLabel)]") }

        if ($protSkip.Count -gt 0) {
            $lines.Add('')
            $lines.Add("系统保护将跳过 $($protSkip.Count) 项（保持启用防误伤）：")
            foreach ($row in ($protSkip | Select-Object -First 10)) { $lines.Add("  * $($row.DisplayName)") }
        }
        if ($adminSkip.Count -gt 0) {
            $lines.Add('')
            $lines.Add("需要管理员权限将跳过 $($adminSkip.Count) 项（可点右上角【以管理员重启】后操作）。")
        }
        [System.Windows.MessageBox]::Show(($lines -join "`n"), '模拟预览（未更改启动项）', 'OK', 'Information') | Out-Null
    } catch {
        Show-SGError "模拟预览失败：`n$($_.Exception.Message)"
    }
})

$script:ApplyButton.add_Click({
    try {
        Save-SGCurrentWhitelist
        if (-not (Test-Path -LiteralPath $script:SGPaths.InitialBackupPath)) {
            Save-SGBackupSnapshot -IsInitial
        }

        $disabled = 0
        $enabled = 0
        $protectedSkipped = 0
        $adminSkipped = 0
        $failures = New-Object 'System.Collections.Generic.List[string]'

        foreach ($row in $script:Items) {
            $shouldEnable = [bool]$row.IsAllowed
            if ($shouldEnable -and -not $row.IsEnabled) {
                if ($row.RequiresAdmin -and -not $script:IsAdmin) {
                    $adminSkipped++
                    continue
                }
                try {
                    $result = Set-SGStartupItemState -Item $row.OriginalItem -Enable $true
                    if ($result.Success -and $result.Changed) { $enabled++ }
                    elseif (-not $result.Success) { $failures.Add("$($row.DisplayName)：$($result.Message)") }
                } catch {
                    $failures.Add("$($row.DisplayName)：$($_.Exception.Message)")
                }
            } elseif (-not $shouldEnable -and $row.IsEnabled) {
                if ($row.IsSystemProtected -and [bool]$script:ProtectSystem.IsChecked) {
                    $protectedSkipped++
                    continue
                }
                if ($row.RequiresAdmin -and -not $script:IsAdmin) {
                    $adminSkipped++
                    continue
                }
                try {
                    $result = Set-SGStartupItemState -Item $row.OriginalItem -Enable $false
                    if ($result.Success -and $result.Changed) { $disabled++ }
                    elseif (-not $result.Success) { $failures.Add("$($row.DisplayName)：$($result.Message)") }
                } catch {
                    $failures.Add("$($row.DisplayName)：$($_.Exception.Message)")
                }
            }
        }

        Invoke-SGScan
        $message = "操作完成。`n`n已禁用：$disabled 项`n已启用：$enabled 项`n系统保护跳过：$protectedSkipped 项`n需要管理员权限跳过：$adminSkipped 项"
        if ($adminSkipped -gt 0) { $message += "`n`n部分项目需要管理员权限，请使用右上角【以管理员重启】后再次操作。" }
        if ($failures.Count -gt 0) {
            $message += "`n`n未成功项目：`n" + ($failures -join "`n")
        }
        [System.Windows.MessageBox]::Show($message, '白名单拦截结果', 'OK', $(if ($failures.Count -gt 0) { 'Warning' } else { 'Information' })) | Out-Null
    } catch {
        Show-SGError "执行拦截失败：`n$($_.Exception.Message)"
    }
})

$script:GuardButton.add_Click({
    $mode = if ([string]$script:GuardButton.Content -match '关闭') { 'UninstallTasks' } else { 'InstallTasks' }
    if (-not $script:IsAdmin) {
        $answer = [System.Windows.MessageBox]::Show(
            '开机抢跑守护通常需要管理员权限。是否现在请求管理员权限执行？',
            '需要管理员权限',
            'YesNo',
            'Question'
        )
        if ($answer -eq 'Yes') { Start-SGElevatedGuard -Mode $mode }
        return
    }
    Invoke-SGGuardScript -Mode $mode
})

$script:RestoreButton.add_Click({
    $answer = [System.Windows.MessageBox]::Show(
        '确定恢复到首次修改前的开机启动状态吗？此操作会按初始快照恢复启动项。',
        '确认恢复',
        'YesNo',
        'Warning'
    )
    if ($answer -ne 'Yes') { return }
    try {
        $restoreRes = Restore-SGFromBackup
        Invoke-SGScan
        if ($restoreRes -and $restoreRes.Message) {
            Show-SGError "恢复未能完成：`n$($restoreRes.Message)"
        } elseif ($restoreRes) {
            [System.Windows.MessageBox]::Show(
                "已完成初始状态恢复。`n`n已恢复变更：$($restoreRes.Changed) 项`n原本一致：$($restoreRes.Unchanged) 项`n未能恢复：$($restoreRes.Failed) 项",
                'StartupGuard', 'OK', $(if ($restoreRes.Failed -gt 0) { 'Warning' } else { 'Information' })
            ) | Out-Null
        } else {
            [System.Windows.MessageBox]::Show('已完成初始状态恢复。', 'StartupGuard', 'OK', 'Information') | Out-Null
        }
    } catch {
        Show-SGError "恢复失败：`n$($_.Exception.Message)"
    }
})

$script:LogsButton.add_Click({
    $logPath = [string]$script:SGPaths.LogPath
    $logDir = [string]$script:SGPaths.LogDir

    $logWindow = New-Object System.Windows.Window
    $logWindow.Title = 'StartupGuard · 日志'
    $logWindow.Width = 900
    $logWindow.Height = 600
    $logWindow.MinWidth = 600
    $logWindow.MinHeight = 400
    $logWindow.WindowStartupLocation = 'CenterOwner'
    $logWindow.Owner = $script:Window
    $logWindow.FontFamily = 'Microsoft YaHei UI'
    $logWindow.Background = [System.Windows.Media.Brushes]::White

    $panel = New-Object System.Windows.Controls.DockPanel
    $panel.Margin = '12'
    $buttons = New-Object System.Windows.Controls.StackPanel
    $buttons.Orientation = 'Horizontal'
    [System.Windows.Controls.DockPanel]::SetDock($buttons, 'Bottom')

    $refreshLog = New-Object System.Windows.Controls.Button
    $refreshLog.Content = '刷新'
    $refreshLog.Margin = '4'
    $refreshLog.Padding = '12,6'
    $openDir = New-Object System.Windows.Controls.Button
    $openDir.Content = '打开日志目录'
    $openDir.Margin = '4'
    $openDir.Padding = '12,6'
    $buttons.Children.Add($refreshLog) | Out-Null
    $buttons.Children.Add($openDir) | Out-Null

    $text = New-Object System.Windows.Controls.TextBox
    $text.IsReadOnly = $true
    $text.AcceptsReturn = $true
    $text.AcceptsTab = $true
    $text.TextWrapping = 'NoWrap'
    $text.VerticalScrollBarVisibility = 'Auto'
    $text.HorizontalScrollBarVisibility = 'Auto'
    $text.FontFamily = 'Consolas'
    $text.FontSize = 12
    $text.Background = [System.Windows.Media.Brushes]::WhiteSmoke

    [void]$panel.Children.Add($buttons)
    [void]$panel.Children.Add($text)
    $logWindow.Content = $panel

    $loadLog = {
        try {
            if (Test-Path -LiteralPath $logPath) {
                $content = Get-Content -LiteralPath $logPath -Tail 2000 -ErrorAction Stop
                $text.Text = $content -join "`r`n"
                $text.ScrollToEnd()
            } else {
                $text.Text = "日志文件尚不存在：`r`n$logPath"
            }
        } catch {
            $text.Text = "读取日志失败：`r`n$($_.Exception.Message)"
        }
    }
    $refreshLog.add_Click($loadLog)
    $openDir.add_Click({
        if (Test-Path -LiteralPath $logDir) {
            Start-Process explorer.exe -ArgumentList "`"$logDir`""
        } else {
            [System.Windows.MessageBox]::Show("日志目录不存在：`n$logDir", 'StartupGuard', 'OK', 'Information') | Out-Null
        }
    })
    & $loadLog
    $logWindow.ShowDialog() | Out-Null
})

$script:Window.ShowDialog() | Out-Null