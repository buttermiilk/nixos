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

if (-not ('RinSetup.Power' -as [type])) {
    Add-Type -Namespace RinSetup -Name Power -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);
public static void KeepAwake() { SetThreadExecutionState(0x80000003u); }
public static void AllowSleep() { SetThreadExecutionState(0x80000000u); }
'@
}

function Read-YesNo([string]$prompt) {
    # Flush any buffered keypresses (e.g. from waking the screen) before asking.
    try {
        while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) }
    } catch { }
    Write-Host -NoNewline "$prompt [Y/N]: "
    try {
        while ($true) {
            $key = [Console]::ReadKey($true)
            if ($key.KeyChar -eq 'y' -or $key.KeyChar -eq 'Y') {
                Write-Host 'Y'
                return $true
            }
            if ($key.KeyChar -eq 'n' -or $key.KeyChar -eq 'N') {
                Write-Host 'N'
                return $false
            }
        }
    } catch {
        # Fallback when stdin is redirected (non-interactive).
        while ($true) {
            $line = Read-Host
            if ($line -match '^[yY]$') { return $true }
            if ($line -match '^[nN]$') { return $false }
            Write-Host -NoNewline "Please answer Y or N: "
        }
    }
}

$arguments = @(
    '-I', '-X', 'utf8', "$Tools\sh1m3ji_portable.py", 'windows-setup',
    '--tools', $Tools, '--state', $state, '--settings', "$Tools\backup-settings.json"
)
if ($Repository) { $arguments += @('--repository', $Repository) }

$addedPathExclusion = $false
$wsWasRunning = $false

# Keep the system and display awake during the restore (ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED).
[RinSetup.Power]::KeepAwake()
try {
    # Defender real-time scanning on newly written files and Windows Search indexing cut restore
    # throughput in half on large small-file trees; pause both for the restore and restore them after.
    try {
        Add-MpPreference -ExclusionPath $env:USERPROFILE -ErrorAction Stop
        $addedPathExclusion = $true
    } catch { }
    try {
        $ws = Get-Service -Name 'WSearch' -ErrorAction SilentlyContinue
        if ($ws -and $ws.Status -eq 'Running') {
            Stop-Service -Name 'WSearch' -Force -ErrorAction Stop
            $wsWasRunning = $true
        }
    } catch { }

    while ($true) {
        Write-Host ''
        Write-Host "Restoring from the backup. Looking for 'Machine Backup Files\sh1m3ji-age-pq-recovery.txt.age'."
        Write-Host 'Type the recovery key passphrase when asked.'
        $prevErrorAction = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & $python @arguments 2>&1 | ForEach-Object { "$_" } | Out-Host
            $code = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevErrorAction
        }
        if ($code -eq 0) {
            & "$Tools\Register-PortableBackup.ps1" -Tools $Tools | Out-Host
            exit 0
        }
        Write-Host ''
        Write-Host "Restore did not finish (exit code $code). Check the messages above." -ForegroundColor Yellow
        if (-not (Read-YesNo 'Retry restore?')) {
            exit 2
        }
    }
} finally {
    if ($addedPathExclusion) {
        try { Remove-MpPreference -ExclusionPath $env:USERPROFILE -ErrorAction SilentlyContinue } catch { }
    }
    if ($wsWasRunning) {
        try { Start-Service -Name 'WSearch' -ErrorAction SilentlyContinue } catch { }
    }
    [RinSetup.Power]::AllowSleep()
}
