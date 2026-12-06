#Requires -RunAsAdministrator
# First sign-in: find the passphrase-protected recovery key on a connected drive, store the backup
# credentials (admin-only), restore the portable items from the newest NixOS or Windows snapshot,
# and register the backup task. Exits 0 when the restore completed, 2 when it was skipped.
[CmdletBinding()]
param(
    [string]$Tools = (Join-Path $env:ProgramFiles 'RinSetup\Backup'),
    [string]$Repository
)

$ErrorActionPreference = 'Stop'
$state = Join-Path $env:ProgramData 'RinSetup\Backup'
$python = Join-Path $env:ProgramFiles 'Python314\python.exe'
if (-not (Test-Path -LiteralPath $python -PathType Leaf)) { throw 'Python 3.14 is needed for the restore.' }

$arguments = @(
    '-I', '-X', 'utf8', "$Tools\sh1m3ji_portable.py", 'windows-setup',
    '--tools', $Tools, '--state', $state, '--settings', "$Tools\backup-settings.json"
)
if ($Repository) { $arguments += @('--repository', $Repository) }

while ($true) {
    Write-Host ''
    Write-Host "Restoring from the backup. Looking for 'Machine Backup Files\sh1m3ji-age-pq-recovery.txt.age'."
    Write-Host 'Type the recovery key passphrase when asked.'
    & $python @arguments | Out-Host
    if ($LASTEXITCODE -eq 0) {
        & "$Tools\Register-PortableBackup.ps1" -Tools $Tools | Out-Host
        exit 0
    }
    $answer = Read-Host 'The restore did not finish. Connect the drive with the recovery key and press Enter to retry, or type skip'
    if ($answer -eq 'skip') { exit 2 }
}
