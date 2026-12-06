#Requires -RunAsAdministrator
# Registers "\RinSetup\Apply settings": elevated as Rin, at sign-in and daily (catching up after the
# machine was off), through a headless console so no window flashes. Applies once right away.
[CmdletBinding()]
param([string]$Tools = (Join-Path $env:ProgramFiles 'RinSetup\State'))

$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$powershell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$conhost = Join-Path $env:WINDIR 'System32\conhost.exe'
$action = New-ScheduledTaskAction -Execute $conhost -Argument (
    "--headless `"$powershell`" -NoProfile -ExecutionPolicy Bypass -File `"$Tools\Apply-Settings.ps1`"")
$atLogOn = New-ScheduledTaskTrigger -AtLogOn -User $identity
$atLogOn.Delay = 'PT1M'  # after Explorer and the tray have started
$daily = New-ScheduledTaskTrigger -Daily -At '12:30'
$principal = New-ScheduledTaskPrincipal -UserId $identity -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Hours 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'Apply settings' -Action $action -Trigger $atLogOn, $daily `
    -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'Apply settings'
Write-Host 'Registered the settings task; it keeps the declared Windows settings in place.'
