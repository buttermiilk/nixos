#Requires -RunAsAdministrator
# Run by the "\RinSetup\Portable backup" task (elevated, as Rin) to back up the portable items.
# The task starts it through a headless console, which hides the exit code, so the result goes to
# portable-backup-status.json for the tray.
[CmdletBinding()]
param([switch]$DryRun)

$ErrorActionPreference = 'Stop'
$tools = Split-Path -Parent $PSCommandPath
$state = Join-Path $env:ProgramData 'RinSetup\Backup'
$log = Join-Path $env:LOCALAPPDATA 'RinSetup\portable-backup.log'
$status = Join-Path $env:LOCALAPPDATA 'RinSetup\portable-backup-status.json'
$code = 1
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $log) -Force
Start-Transcript -LiteralPath $log -Append | Out-Null
try {
    foreach ($file in 'settings.json', 'portable.json', 'restic-password', 'rclone.conf') {
        if (-not (Test-Path -LiteralPath (Join-Path $state $file) -PathType Leaf)) {
            throw "Backup credentials are missing ($file). Run First-Logon.ps1 -RestoreOnly first."
        }
    }
    $settings = Get-Content -LiteralPath "$state\settings.json" -Raw | ConvertFrom-Json
    $python = Join-Path $env:ProgramFiles 'Python314\python.exe'
    if (-not (Test-Path -LiteralPath $python -PathType Leaf)) { throw 'Python 3.14 is not installed.' }

    $env:PATH = "$tools\bin;$env:PATH"
    $env:RESTIC_REPOSITORY = $settings.repository
    $env:RESTIC_PASSWORD_FILE = "$state\restic-password"
    $env:RCLONE_CONFIG = "$state\rclone.conf"
    $env:RCLONE_TPSLIMIT = '8'
    $env:RCLONE_TPSLIMIT_BURST = '8'
    $arguments = @(
        '-I', '-X', 'utf8', "$tools\sh1m3ji_portable.py", 'windows-backup',
        '--manifest', "$state\portable.json",
        '--restic', "$tools\bin\restic.exe",
        '--use-fs-snapshot'
    )
    if ($DryRun) { $arguments += '--dry-run' }
    & $python @arguments | Out-Host
    $code = $LASTEXITCODE
    if ($code -ne 0) { throw "Portable backup failed with exit code $code." }
} finally {
    Stop-Transcript | Out-Null
    if (-not $DryRun) {
        [ordered]@{ finished = (Get-Date).ToString('o'); exitCode = $code } | ConvertTo-Json |
            Set-Content -LiteralPath $status -Encoding UTF8
    }
}
