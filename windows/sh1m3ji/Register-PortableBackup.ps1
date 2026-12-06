#Requires -RunAsAdministrator
# Registers the on-demand backup task and the tray menu started at sign-in, then starts the tray.
[CmdletBinding()]
param([string]$Tools = (Join-Path $env:ProgramFiles 'RinSetup\Backup'))

$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$powershell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
# A headless console keeps PowerShell windowless even when Windows Terminal is the default terminal.
$conhost = Join-Path $env:WINDIR 'System32\conhost.exe'
function New-HiddenAction([string]$script, [string]$extra = '') {
    New-ScheduledTaskAction -Execute $conhost -Argument (
        "--headless `"$powershell`" -NoProfile -ExecutionPolicy Bypass $extra-File `"$Tools\$script`"")
}

# Elevated as Rin (not SYSTEM) so known folders resolve to Rin's and VSS is available. Rin can
# start it without a UAC prompt, which is why its files stay in admin-only Program Files.
$principal = New-ScheduledTaskPrincipal -UserId $identity -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Hours 12) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'Portable backup' -Action (New-HiddenAction 'Backup-Portable.ps1') `
    -Principal $principal -Settings $settings -Force | Out-Null

# The tray runs unelevated at sign-in. A task, unlike a Startup-folder shortcut, does not make
# Windows announce "Windows PowerShell is now configured to run when you log in".
$principal = New-ScheduledTaskPrincipal -UserId $identity -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'Portable backup tray' `
    -Action (New-HiddenAction 'Portable-Tray.ps1' '-STA ') -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $identity) `
    -Principal $principal -Settings $settings -Force | Out-Null
Remove-Item -LiteralPath (Join-Path ([Environment]::GetFolderPath('Startup')) 'Portable backup.lnk') -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskPath '\RinSetup\' -TaskName 'Portable backup tray'
Write-Host 'Registered the portable backup task and tray menu.'
