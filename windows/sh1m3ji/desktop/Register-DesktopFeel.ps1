#Requires -RunAsAdministrator
# Registers at-logon scheduled tasks for AltSnap (elevated), AutoHotkey v2 hotkeys + cursor clamp
# (elevated), and Flow Launcher (unelevated), then starts them immediately.
[CmdletBinding()]
param([string]$DesktopTools = (Join-Path $env:ProgramFiles 'RinSetup\Desktop'))

$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$elevated = New-ScheduledTaskPrincipal -UserId $identity -LogonType Interactive -RunLevel Highest
$limited = New-ScheduledTaskPrincipal -UserId $identity -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $identity

$altSnapExe = Join-Path $DesktopTools 'AltSnap\AltSnap.exe'
if (Test-Path -LiteralPath $altSnapExe -PathType Leaf) {
    $action = New-ScheduledTaskAction -Execute $altSnapExe -WorkingDirectory (Split-Path -Parent $altSnapExe)
    Register-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'AltSnap' -Action $action `
        -Trigger $trigger -Principal $elevated -Settings $settings -Force | Out-Null
    Start-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'AltSnap'
}

$ahkExe = Join-Path $DesktopTools 'AutoHotkey\AutoHotkey64.exe'
$ahkScript = Join-Path $DesktopTools 'sh1m3ji-hotkeys.ahk'
if ((Test-Path -LiteralPath $ahkExe -PathType Leaf) -and (Test-Path -LiteralPath $ahkScript -PathType Leaf)) {
    $action = New-ScheduledTaskAction -Execute $ahkExe -Argument "`"$ahkScript`"" -WorkingDirectory $DesktopTools
    Register-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'Desktop hotkeys' -Action $action `
        -Trigger $trigger -Principal $elevated -Settings $settings -Force | Out-Null
    Start-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'Desktop hotkeys'
}

$flowExe = Join-Path $env:LOCALAPPDATA 'Programs\RinSetup\FlowLauncher\Flow.Launcher.exe'
if (Test-Path -LiteralPath $flowExe -PathType Leaf) {
    $action = New-ScheduledTaskAction -Execute $flowExe -WorkingDirectory (Split-Path -Parent $flowExe)
    Register-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'Flow Launcher' -Action $action `
        -Trigger $trigger -Principal $limited -Settings $settings -Force | Out-Null
    Start-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'Flow Launcher'
}

Write-Host 'Registered desktop feel tasks (AltSnap, Desktop hotkeys, Flow Launcher).'
