# Build VM first sign-in (build-vm.sh install): OpenSSH with the generated key, no sleep.
$ErrorActionPreference = 'Continue'
Start-Transcript -Path C:\vm-setup.log -Append
$media = Split-Path -Parent $PSCommandPath
powercfg /change standby-timeout-ac 0; powercfg /change monitor-timeout-ac 0; powercfg /hibernate off
for ($i = 0; $i -lt 20; $i++) {
    $cap = Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 -ErrorAction SilentlyContinue
    if ((Get-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0).State -eq 'Installed') { break }
    Start-Sleep -Seconds 30
}
New-Item -ItemType Directory -Force C:\ProgramData\ssh | Out-Null
Copy-Item "$media\vm_key.pub" C:\ProgramData\ssh\administrators_authorized_keys -Force
icacls C:\ProgramData\ssh\administrators_authorized_keys /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null
New-ItemProperty -Path HKLM:\SOFTWARE\OpenSSH -Name DefaultShell -Value 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' -PropertyType String -Force | Out-Null
Set-Service sshd -StartupType Automatic; Start-Service sshd
Set-NetFirewallRule -Name OpenSSH-Server-In-TCP -Profile Any -ErrorAction SilentlyContinue
if (-not (Get-NetFirewallRule -Name OpenSSH-Server-In-TCP -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name OpenSSH-Server-In-TCP -DisplayName 'OpenSSH Server' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 -Profile Any | Out-Null
}
Set-Content C:\vm-setup.done (Get-Date -Format o)
Stop-Transcript
