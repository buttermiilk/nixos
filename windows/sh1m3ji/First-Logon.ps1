#Requires -RunAsAdministrator
[CmdletBinding()]
param([switch]$RestoreOnly)

$ErrorActionPreference = 'Stop'
if ($env:USERNAME -ine 'Rin') { throw 'Run this from the Rin account.' }
$state = Join-Path $env:LOCALAPPDATA 'RinSetup'
$null = New-Item -ItemType Directory -Path $state -Force
Start-Transcript -LiteralPath "$state\setup.log" -Append | Out-Null

try {
    if (-not $RestoreOnly -and -not (Test-Path -LiteralPath "$state\password-changed")) {
        Write-Host 'Replace the temporary ISO password for Rin. Windows will ask you to type the new password twice.'
        & net.exe user Rin '*'
        if ($LASTEXITCODE -ne 0) { throw 'Rin password change failed. Run this script again to finish setup.' }
        New-Item -ItemType File -Path "$state\password-changed" -Force | Out-Null
    }

    if (-not $RestoreOnly -and -not (Test-Path -LiteralPath "$state\account-picture-set")) {
        try {
            & "$PSScriptRoot\Set-AccountPicture.ps1" -CurrentUser
            New-Item -ItemType File -Path "$state\account-picture-set" -Force | Out-Null
        } catch {
            Write-Warning "Windows could not set Rin's account picture: $($_.Exception.GetBaseException().Message)"
        }
    }

    if (-not $RestoreOnly -and -not (Test-Path -LiteralPath "$state\wallpapers-set")) {
        try {
            & "$PSScriptRoot\Set-Wallpapers.ps1"
            New-Item -ItemType File -Path "$state\wallpapers-set" -Force | Out-Null
        } catch {
            Write-Warning "Windows could not finish setting the wallpapers: $($_.Exception.GetBaseException().Message)"
        }
    }

    if (-not $RestoreOnly -and (Test-Path -LiteralPath "$PSScriptRoot\Install-Fonts.ps1") -and
        -not (Test-Path -LiteralPath "$state\fonts-installed")) {
        try {
            & "$PSScriptRoot\Install-Fonts.ps1"
            New-Item -ItemType File -Path "$state\fonts-installed" -Force | Out-Null
        } catch {
            Write-Warning "Windows could not finish installing bundled fonts: $($_.Exception.GetBaseException().Message)"
        }
    }

    # Restore the portable items from the backup; the recovery key must be on a connected drive.
    $portableTools = Join-Path $env:ProgramFiles 'RinSetup\Backup'
    if (-not (Test-Path -LiteralPath "$state\portable-restored")) {
        & "$PSScriptRoot\Install-Apps.ps1" -RestorePrerequisitesOnly
        & "$portableTools\Restore-Portable.ps1" -Tools $portableTools
        if ($LASTEXITCODE -eq 0) {
            $null = New-Item -ItemType File -Path "$state\portable-restored" -Force
        } elseif (-not $RestoreOnly) {
            Write-Warning 'The restore was skipped. Connect the recovery key drive and run First-Logon.ps1 -RestoreOnly later.'
        }
    }

    # BitLocker (TPM) with a recovery password, shown once and saved to the key drive when it is connected.
    $bitLockerError = $null
    if (-not $RestoreOnly -and -not (Test-Path -LiteralPath "$state\bitlocker-enabled")) {
        try {
            & "$PSScriptRoot\Enable-DeviceEncryption.ps1" -Tools $portableTools
            New-Item -ItemType File -Path "$state\bitlocker-enabled" -Force | Out-Null
        } catch {
            $bitLockerError = "BitLocker was not turned on: $($_.Exception.GetBaseException().Message)"
            Write-Warning $bitLockerError
        }
    }

    $appError = $null
    if (-not $RestoreOnly) {
        try { & "$PSScriptRoot\Install-Apps.ps1" } catch {
            $appError = $_
            Write-Warning $_.Exception.Message
        }
    }

    $winUtilConfig = Join-Path $PSScriptRoot 'winutil.json'
    $winUtilExit = 0
    if (-not $RestoreOnly -and (Test-Path -LiteralPath $winUtilConfig) -and
        -not (Test-Path -LiteralPath "$state\winutil-applied")) {
        # WPFTweaksDisableStoreSearch denies access to the Store's store.db, which a new profile
        # only gets once the Store has run; without it the tweak (and so WinUtil) fails. An empty
        # placeholder takes the same deny, so the Store can neither create nor read its search db.
        if ('WPFTweaksDisableStoreSearch' -in @(Get-Content -LiteralPath $winUtilConfig -Raw | ConvertFrom-Json)) {
            $storeDb = Join-Path $env:LOCALAPPDATA 'Packages\Microsoft.WindowsStore_8wekyb3d8bbwe\LocalState\store.db'
            if (-not (Test-Path -LiteralPath $storeDb)) {
                $null = New-Item -ItemType Directory -Path (Split-Path -Parent $storeDb) -Force
                $null = New-Item -ItemType File -Path $storeDb
            }
        }
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\winutil.ps1" -Config $winUtilConfig
        $winUtilExit = $LASTEXITCODE
        if ($winUtilExit -eq 0) {
            New-Item -ItemType File -Path "$state\winutil-applied" -Force | Out-Null
        }
    }
    $preferences = Join-Path $PSScriptRoot 'preferences.json'
    if (-not $RestoreOnly -and (Test-Path -LiteralPath $preferences)) {
        foreach ($item in (Get-Content -LiteralPath $preferences -Raw | ConvertFrom-Json)) {
            if ($null -eq $item.value) {
                if (Test-Path -LiteralPath $item.path) {
                    Remove-ItemProperty -LiteralPath $item.path -Name $item.name -ErrorAction SilentlyContinue
                }
            } else {
                if (-not (Test-Path -LiteralPath $item.path)) {
                    New-Item -Path $item.path -Force | Out-Null
                }
                New-ItemProperty -LiteralPath $item.path -Name $item.name -Value $item.value -PropertyType DWord -Force | Out-Null
            }
        }
    }
    $oosu = Join-Path $PSScriptRoot 'OOSU10.exe'
    $oosuConfig = Join-Path $PSScriptRoot 'ooshutup10.cfg'
    if (-not $RestoreOnly -and (Test-Path -LiteralPath $oosu)) {
        if ((Test-Path -LiteralPath $oosuConfig) -and -not (Test-Path -LiteralPath "$state\oosu-applied")) {
            Write-Host 'Applying O&O ShutUp10++ privacy preset...'
            $oosuProc = Start-Process -FilePath $oosu -ArgumentList "`"$oosuConfig`"", '/quiet' -Wait -PassThru
            if ($oosuProc.ExitCode -ne 0) {
                Write-Warning "O&O ShutUp10++ exited with code $($oosuProc.ExitCode)."
            } else {
                New-Item -ItemType File -Path "$state\oosu-applied" -Force | Out-Null
            }
        } elseif (-not (Test-Path -LiteralPath $oosuConfig) -and -not (Test-Path -LiteralPath "$state\oosu-opened")) {
            Start-Process -FilePath $oosu
            New-Item -ItemType File -Path "$state\oosu-opened" -Force | Out-Null
        }
    }
    # From here on, the declared settings (generated from Nix) are kept in place at sign-in and daily.
    $stateTools = Join-Path $env:ProgramFiles 'RinSetup\State'
    if (-not $RestoreOnly -and $winUtilExit -eq 0 -and (Test-Path -LiteralPath "$stateTools\Register-Settings.ps1") -and
        -not (Test-Path -LiteralPath "$state\settings-registered")) {
        & "$stateTools\Register-Settings.ps1" -Tools $stateTools
        New-Item -ItemType File -Path "$state\settings-registered" -Force | Out-Null
    }
    # Encryption has had the app installs to finish; protection comes on now.
    if (-not $RestoreOnly -and -not $bitLockerError -and -not (Test-Path -LiteralPath "$state\bitlocker-on")) {
        try {
            & "$PSScriptRoot\Enable-DeviceEncryption.ps1" -Finish
            New-Item -ItemType File -Path "$state\bitlocker-on" -Force | Out-Null
        } catch {
            $bitLockerError = $_.Exception.GetBaseException().Message
        }
    }
    if ($winUtilExit -ne 0) { throw "WinUtil exited with code $winUtilExit. Review the log and run this script to retry." }
    if ($appError) { throw $appError }
    if ($bitLockerError) { throw "$bitLockerError Run this script again to retry." }
    Write-Host ''
    if ($RestoreOnly) {
        Write-Host 'Restore step finished.' -ForegroundColor Green
    } else {
        Write-Host 'Setup finished. Restart Windows to finish applying the tweaks.' -ForegroundColor Green
    }
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host "Log $state\setup.log"
    throw
} finally {
    Stop-Transcript | Out-Null
    # At first sign-in this runs in its own window, which would close with the result
    # (or the error) still on screen.
    if (-not $RestoreOnly) { $null = Read-Host 'Press Enter to close this window' }
}
