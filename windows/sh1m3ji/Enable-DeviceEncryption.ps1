#Requires -RunAsAdministrator
# First sign-in: protect the system drive with BitLocker (TPM only, like device encryption) and a
# recovery password. A local account has nowhere to escrow that password, so it is saved next to the
# backup recovery key on the key drive, age-encrypted to the SOPS recipients, and shown once to be
# written down. Protection only comes on once encryption has finished, so First-Logon calls this again
# with -Finish at its end, an hour of app installs later.
[CmdletBinding()]
param(
    [string]$Tools = (Join-Path $env:ProgramFiles 'RinSetup\Backup'),
    [switch]$Finish
)

$ErrorActionPreference = 'Stop'
$mount = $env:SystemDrive

function Get-Protectors([string]$type) {
    @((Get-BitLockerVolume -MountPoint $mount).KeyProtector | Where-Object { [string]$_.KeyProtectorType -eq $type })
}

# The BitLocker module reports failures as non-terminating errors; -ErrorAction Stop makes them stop here.
$stop = @{ ErrorAction = 'Stop'; WarningAction = 'SilentlyContinue' }

if ($Finish) {
    while ([string]($volume = Get-BitLockerVolume -MountPoint $mount).VolumeStatus -eq 'EncryptionInProgress') {
        Write-Host "BitLocker is still encrypting the system drive: $($volume.EncryptionPercentage)%"
        Start-Sleep -Seconds 30
    }
    if ([string]$volume.VolumeStatus -eq 'FullyEncrypted' -and [string]$volume.ProtectionStatus -ne 'On' -and
        (Get-Protectors 'Tpm')) {
        $null = Resume-BitLocker -MountPoint $mount @stop
    }
    $volume = Get-BitLockerVolume -MountPoint $mount
    if ([string]$volume.VolumeStatus -ne 'FullyEncrypted' -or [string]$volume.ProtectionStatus -ne 'On' -or
        -not (Get-Protectors 'Tpm')) {
        throw "BitLocker protection is not on (volume $($volume.VolumeStatus), protection $($volume.ProtectionStatus))."
    }
    Write-Host 'BitLocker protection is on.'
    return
}

$tpm = Get-Tpm
if (-not $tpm.TpmPresent -or -not $tpm.TpmReady) { throw 'BitLocker needs the TPM, and Windows reports it as not ready.' }

Write-Host 'Turning on BitLocker for the system drive...'
$volume = Get-BitLockerVolume -MountPoint $mount
if ([string]$volume.VolumeStatus -eq 'FullyDecrypted') {
    # Windows' default XTS-AES 128; only the used space needs encrypting on a new install.
    $null = Enable-BitLocker -MountPoint $mount -UsedSpaceOnly -TpmProtector -SkipHardwareTest @stop
} elseif (-not (Get-Protectors 'Tpm')) {
    # Device encryption already encrypted the drive with a clear key ("waiting for activation").
    $null = Add-BitLockerKeyProtector -MountPoint $mount -TpmProtector @stop
}
if (-not (Get-Protectors 'RecoveryPassword')) {
    $null = Add-BitLockerKeyProtector -MountPoint $mount -RecoveryPasswordProtector @stop
}
$volume = Get-BitLockerVolume -MountPoint $mount
if ([string]$volume.VolumeStatus -eq 'FullyEncrypted' -and [string]$volume.ProtectionStatus -ne 'On') {
    $null = Resume-BitLocker -MountPoint $mount @stop
}

# Both protectors and a drive that is encrypting (or done) are needed; anything else is reported, not shown as done.
$volume = Get-BitLockerVolume -MountPoint $mount
if (-not (Get-Protectors 'Tpm') -or -not (Get-Protectors 'RecoveryPassword') -or
    [string]$volume.VolumeStatus -notin 'EncryptionInProgress', 'FullyEncrypted') {
    throw "BitLocker did not turn on (volume $($volume.VolumeStatus), protection $($volume.ProtectionStatus))."
}

$recovery = Get-Protectors 'RecoveryPassword'
$note = @(
    "sh1m3ji BitLocker recovery key for $mount, created $(Get-Date -Format 'yyyy-MM-dd HH:mm K')."
    'Windows asks for it when the firmware, Secure Boot keys, or boot files change unexpectedly.'
    ''
)
foreach ($protector in $recovery) {
    $note += "Key ID:       $($protector.KeyProtectorId.Trim('{}').Substring(0, 8))  ($($protector.KeyProtectorId))"
    $note += "Recovery key: $($protector.RecoveryPassword)"
}

# Saved beside the backup recovery key, readable with either SOPS age key (`age -d -i <key>`).
$saved = $null
$partial = $null
$drives = @(Get-PSDrive -PSProvider FileSystem | Where-Object {
    Test-Path -LiteralPath (Join-Path $_.Root 'Machine Backup Files\sh1m3ji-age-pq-recovery.txt.age') -PathType Leaf
})
if ($drives.Count -eq 1) {
    try {
        $recipients = @(Select-String -LiteralPath "$Tools\secrets\secrets.yaml" -Pattern 'recipient:\s*(age1[0-9a-z]+)' -AllMatches |
            ForEach-Object { $_.Matches } | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        if (-not $recipients) { throw 'no age recipients in secrets.yaml' }
        $target = Join-Path $drives[0].Root 'Machine Backup Files\sh1m3ji-bitlocker-recovery.txt.age'
        $partial = "$target.partial"
        $ageArgs = @('--encrypt', '--armor', '--output', $partial) + @($recipients | ForEach-Object { '--recipient', $_ })
        ($note -join "`n") | & "$Tools\bin\age.exe" @ageArgs
        if ($LASTEXITCODE -ne 0) { throw "age exited with code $LASTEXITCODE" }
        Move-Item -LiteralPath $partial -Destination $target -Force
        $saved = $target
    } catch {
        if ($partial) { Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue }
        Write-Warning "The recovery key could not be saved to the key drive: $($_.Exception.Message)"
    }
} else {
    Write-Warning 'The key drive is not connected, so the recovery key is only shown here.'
}

Write-Host ''
Write-Host 'BitLocker recovery key. Write it down, or put it in your password manager, now:' -ForegroundColor Yellow
foreach ($protector in $recovery) {
    Write-Host "  Key ID $($protector.KeyProtectorId.Trim('{}').Substring(0, 8))   $($protector.RecoveryPassword)" -ForegroundColor Yellow
}
if ($saved) { Write-Host "An encrypted copy is on the key drive: $saved" }
Write-Host 'Show it again later with: manage-bde -protectors -get C:'
$null = Read-Host 'Press Enter once the key is saved somewhere off this laptop'
