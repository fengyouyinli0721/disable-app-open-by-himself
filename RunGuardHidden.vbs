Option Explicit
Dim fso, dir, guardScript, sh, psExe, mode, scope, cmd, rc
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
guardScript = fso.BuildPath(dir, "StartupGuard.ps1")
psExe = sh.ExpandEnvironmentStrings("%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe")

scope = "All"
mode = "Enforce"
If WScript.Arguments.Count >= 1 Then
    scope = WScript.Arguments(0)
End If
If WScript.Arguments.Count >= 2 Then
    mode = WScript.Arguments(1)
End If

cmd = """" & psExe & """ -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & guardScript & """ -Mode " & mode & " -Scope " & scope & " -Silent"
rc = sh.Run(cmd, 0, True)
WScript.Quit rc
