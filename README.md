# StartupGuard · Windows 开机自启白名单拦截器（稳妥模式）

一个纯 Windows 原生（PowerShell 5.1 / WPF + Windows 计划任务）的**开机自启白名单拦截与防复活工具**，无需安装第三方运行环境，零强杀进程、零破坏系统核心组件，并自带初始快照与一键恢复。

## 核心特性

1. **全面扫描本机自启来源**
   - 注册表 `HKCU` / `HKLM`（64 位及 `WOW6432Node` 32 位）`Run` 与 `RunOnce`
   - 当前用户 / 所有用户启动文件夹（自动解析 `.lnk` 快捷方式真实目标路径）
   - 第三方计划任务（覆盖开机、登录、定时、每日/每周、事件、空闲等触发器；自动避开 `\Microsoft\Windows\*` 系统内置任务）
   - 微软商店 UWP 应用自启任务
   - 自动识别数字签名厂商、当前启停状态，并标记系统关键保护项（如 `SecurityHealth`、`ctfmon` 等）防止误禁。

2. **稳妥拦截，可随时一键恢复**
   - 采用 Windows 原生机制禁用非白名单项：`StartupApproved` 12 字节二进制标记（与任务管理器一致）、`Disable-ScheduledTask`、UWP `State` 值及 `RunOnce` 安全留底移除。
   - 首次执行拦截前自动保存本机初始状态快照，随时可在界面点击 **【一键恢复初始状态】** 完整回滚。

3. **双层“开机抢跑 + 静默防复活”守护**
   - **开机机器层（`StartupGuard_BootMachine`）**：`AtStartup` 触发、`SYSTEM` 最高权限、优先级 `4`，在用户登录与桌面加载前先拦截机器级自启项与计划任务。
   - **登录与定时防复活层（`StartupGuard_LogonUser`）**：登录瞬间抢跑 + 每 20 分钟通过 `wscript.exe` 无窗静默巡检（0 闪蓝框），防止流氓软件在日常使用中悄悄写回自启项。

## 文件说明

| 文件 | 说明 |
|---|---|
| `以管理员启动自启拦截器.bat` | **推荐双击入口**：自动请求管理员权限并无黑框启动图形界面 |
| `启动自启拦截器.bat` | 普通权限启动图形界面（界面右上角也提供【以管理员重启】） |
| `StartupGuardGUI.ps1` | 中文 WPF 图形界面：列表展示全部自启项、搜索筛选、单击勾选白名单、模拟预览、一键应用与恢复 |
| `StartupGuard.ps1` | 后台守护与命令行引擎（支持 `Enforce` / `DryRun` / `Restore` / `InstallTasks` / `UninstallTasks` / `Status` / `ScanJson`） |
| `StartupCore.ps1` | 核心扫描、原生启停控制、白名单管理、原子 JSON 读写与备份恢复模块 |
| `RunGuardHidden.vbs` | 无窗口 VBS 包装器，供用户登录/定时计划任务静默调用 PowerShell，彻底消除蓝框闪烁 |

> 运行后生成的个人白名单、本机备份快照和日志会保存在本地的 `config/`、`backup/`、`logs/` 目录中（已列入 `.gitignore`，不会上传到仓库）。

## 快速开始

1. 克隆或下载本仓库到本地任意目录。
2. 双击运行 **`以管理员启动自启拦截器.bat`**。
3. 界面打开后会自动扫描并列出所有自启动软件，直接勾选你**允许开机自启**的白名单软件。
4. 点击 **【模拟预览】** 确认无误后，点击 **【保存白名单并执行拦截】**。
5. 点击 **【开启开机抢跑守护】** 即可注册双层计划任务，后续每次开机自动按白名单拦截并防复活。

## 命令行用法（可选）

```powershell
# 查看当前守护与白名单状态
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\StartupGuard.ps1 -Mode Status

# 模拟预览（只读不改系统）
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\StartupGuard.ps1 -Mode DryRun

# 按白名单执行一次拦截
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\StartupGuard.ps1 -Mode Enforce

# 一键恢复到首次修改前的初始快照
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\StartupGuard.ps1 -Mode Restore
```

## 系统要求

- Windows 10 / Windows 11（内置 Windows PowerShell 5.1 及 .NET WPF，开箱即用，无需额外依赖）
