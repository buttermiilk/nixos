# FLARE-VM lab guest, first sign-in (run from the answer media by Autounattend.xml).
# Checks it is inside the Hyper-V lab VM, prepares Defender for analysis tools (Tamper Protection
# is the one manual step), then runs the pinned FLARE-VM installer. Finish-Guest.ps1 cleans up
# and shuts down when FLARE-VM is done.
$ErrorActionPreference = 'Stop'
$media = Split-Path -Parent $PSCommandPath
$setup = 'C:\FlareSetup'
$null = New-Item -ItemType Directory -Path $setup -Force
Start-Transcript -LiteralPath "$setup\setup.log" -Append | Out-Null

# FLARE-VM disables Defender and Windows Update and installs from the internet: never on a real PC.
$system = Get-CimInstance Win32_ComputerSystem
if ($system.Manufacturer -ne 'Microsoft Corporation' -or $system.Model -ne 'Virtual Machine') {
    throw 'This setup only runs inside the Hyper-V lab VM.'
}

# Pinned installer (mandiant/flare-vm); packages still come from the vm-packages feed at their latest.
$commit = '5dc321d336f2d1b0c77343bdfd8cd3ac01ba1b37'
$installerHash = '43de9aade1c0dcc5de81394b3ef07b608482f957f32139c5811d77dfc77ca775'

foreach ($file in 'config.xml', 'Finish-Guest.ps1', 'lab-password.txt') {
    Copy-Item -LiteralPath "$media\$file" -Destination $setup -Force
}
$password = (Get-Content -LiteralPath "$setup\lab-password.txt" -Raw).Trim()
# -noChecks skips install.ps1's own version of this; Boxstarter's auto-logon needs it.
Set-LocalUser -Name $env:USERNAME -PasswordNeverExpires $true
Set-ExecutionPolicy -ExecutionPolicy Unrestricted -Scope LocalMachine -Force
# Smart App Control can block unsigned analysis tools (off for good on this install).
New-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -Name VerifiedAndReputablePolicyState `
    -Value 0 -PropertyType DWord -Force | Out-Null

# Tamper Protection cannot be turned off by a script on an unmanaged PC.
$features = 'HKLM:\SOFTWARE\Microsoft\Windows Defender\Features'
while ((Get-ItemProperty -Path $features -ErrorAction SilentlyContinue).TamperProtection -eq 5) {
    Write-Host ''
    Write-Host 'In Windows Security (opening now), turn off Tamper Protection under' -ForegroundColor Yellow
    Write-Host 'Virus & threat protection settings, then come back here.' -ForegroundColor Yellow
    Start-Process 'windowsdefender://threatsettings'
    Read-Host 'Press Enter once Tamper Protection is off'
}
# No real-time scanning (it quarantines the tools) and no sample submission to Microsoft.
$defender = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender'
$policies = @{
    'Real-Time Protection' = @{ DisableRealtimeMonitoring = 1; DisableBehaviorMonitoring = 1; DisableOnAccessProtection = 1; DisableIOAVProtection = 1 }
    'Spynet' = @{ SpynetReporting = 0; SubmitSamplesConsent = 2 }
}
foreach ($key in $policies.Keys) {
    $null = New-Item -Path "$defender\$key" -Force
    foreach ($name in $policies[$key].Keys) {
        New-ItemProperty -Path "$defender\$key" -Name $name -Value $policies[$key][$name] -PropertyType DWord -Force | Out-Null
    }
}
try { Set-MpPreference -DisableRealtimeMonitoring $true -SubmitSamplesConsent 2 -MAPSReporting 0 } catch { Write-Warning $_ }

# Finish-Guest.ps1 runs at every sign-in until FLARE-VM reports completion.
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$setup\Finish-Guest.ps1`""
$principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
Register-ScheduledTask -TaskName 'Lab finish' -Action $action -Trigger (New-ScheduledTaskTrigger -AtLogOn) `
    -Principal $principal -Force | Out-Null

$installer = "$setup\install.ps1"
Invoke-WebRequest -Uri "https://raw.githubusercontent.com/mandiant/flare-vm/$commit/install.ps1" -UseBasicParsing -OutFile $installer
if ((Get-FileHash -LiteralPath $installer).Hash -ne $installerHash) { throw 'FLARE-VM install.ps1 does not match the pinned hash.' }
Unblock-File -LiteralPath $installer
Stop-Transcript | Out-Null
# -noChecks: the checks prompt interactively; the ones that matter are done above.
& $installer -password $password -noWait -noGui -noChecks -customConfig "$setup\config.xml" `
    -customLayout "https://raw.githubusercontent.com/mandiant/flare-vm/$commit/LayoutModification.xml"
