# FLARE-VM lab guest: runs at each sign-in (Boxstarter reboots several times) until FLARE-VM's
# installer.vm writes its completion marker. Then it records the result, removes the lab
# password and auto-logon, and shuts down so New-LabVm.ps1 -Finish can isolate the VM and take
# the clean checkpoint.
$ErrorActionPreference = 'Stop'
$setup = 'C:\FlareSetup'
$done = 'C:\ProgramData\_VM\failed_packages.txt'  # written last by installer.vm
while (-not (Test-Path -LiteralPath $done)) { Start-Sleep -Seconds 30 }
Start-Sleep -Seconds 60  # installer.vm finishes its log and wallpaper after writing the marker

$failed = @(Get-Content -LiteralPath $done | Where-Object { $_.Trim() })
$summary = if ($failed.Count) { 'failed packages: ' + ($failed -join ', ') } else { 'all packages installed' }
Set-Content -LiteralPath "$setup\result.txt" -Value "FLARE-VM finished $(Get-Date -Format s); $summary" -Encoding UTF8

Remove-Item -LiteralPath "$setup\lab-password.txt" -ErrorAction SilentlyContinue
$winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
Set-ItemProperty -Path $winlogon -Name AutoAdminLogon -Value '0'
Remove-ItemProperty -Path $winlogon -Name DefaultPassword -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName 'Lab finish' -Confirm:$false
Stop-Computer -Force
