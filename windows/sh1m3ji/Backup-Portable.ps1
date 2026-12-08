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

    # Close Zen Browser cleanly before reading its SQLite profile (mirrors NixOS quiesce-zen-for-backup).
    $zenProcs = @(Get-Process -Name 'zen' -ErrorAction SilentlyContinue)
    if ($zenProcs.Count) {
        Write-Host 'Closing Zen Browser before reading its profile...'
        foreach ($proc in $zenProcs) { $null = $proc.CloseMainWindow() }
        $deadline = (Get-Date).AddSeconds(30)
        while ((Get-Date) -lt $deadline -and @(Get-Process -Name 'zen' -ErrorAction SilentlyContinue).Count) {
            Start-Sleep -Seconds 1
        }
        if (@(Get-Process -Name 'zen' -ErrorAction SilentlyContinue).Count) {
            throw 'Zen Browser did not exit cleanly before backup.'
        }
    }

    $env:PATH = "$tools\bin;$env:PATH"
    $env:RESTIC_REPOSITORY = $settings.repository
    $env:RESTIC_PASSWORD_FILE = "$state\restic-password"
    $env:RCLONE_CONFIG = "$state\rclone.conf"
    $env:RCLONE_TPSLIMIT = '20'
    $env:RCLONE_TPSLIMIT_BURST = '32'
    $env:RCLONE_DRIVE_CHUNK_SIZE = '64M'
    $env:RCLONE_BUFFER_SIZE = '32M'
    $env:RCLONE_FAST_LIST = 'true'
    $env:RCLONE_DRIVE_PACER_MIN_SLEEP = '10ms'
    $arguments = @(
        '-I', '-X', 'utf8', "$tools\sh1m3ji_portable.py", 'windows-backup',
        '--manifest', "$state\portable.json",
        '--restic', "$tools\bin\restic.exe",
        '--use-fs-snapshot'
    )
    if ($settings.repository -like 'rclone:*') {
        $arguments += @('--restic-option', 'rclone.connections=16')
    }
    if ($DryRun) { $arguments += '--dry-run' }
    $prevErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $python @arguments 2>&1 | ForEach-Object { "$_" } | Out-Host
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevErrorAction
    }
    if ($code -ne 0) { throw "Portable backup failed with exit code $code." }
} finally {
    Stop-Transcript | Out-Null
    if (-not $DryRun) {
        [ordered]@{ finished = (Get-Date).ToString('o'); exitCode = $code } | ConvertTo-Json |
            Set-Content -LiteralPath $status -Encoding UTF8
    }
}
