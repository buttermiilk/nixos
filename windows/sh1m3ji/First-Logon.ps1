#Requires -RunAsAdministrator
[CmdletBinding()]
param([switch]$RestoreOnly)

$ErrorActionPreference = 'Stop'
if ($env:USERNAME -ine 'Rin') { throw 'Run this from the Rin account.' }
$state = Join-Path $env:LOCALAPPDATA 'RinSetup'
$null = New-Item -ItemType Directory -Path $state -Force
Start-Transcript -LiteralPath "$state\setup.log" -Append | Out-Null

function Find-RestoreMedia {
    Get-PSDrive -PSProvider FileSystem | ForEach-Object {
        foreach ($relative in 'RinRestore', 'Machine Backup Files\Some States\backs\RinRestore') {
            $candidate = Join-Path $_.Root $relative
            if (Test-Path -LiteralPath "$candidate\rin-restore.json" -PathType Leaf) {
                $candidate
            }
        }
    }
}

function Find-IdentityPayload([string]$restoreSource) {
    $candidates = @()
    foreach ($fileName in 'rin-identities.tar.age', 'rin-identities.zip.age') {
        if ($restoreSource) {
            $candidates += (Join-Path $restoreSource $fileName)
        }
        Get-PSDrive -PSProvider FileSystem | ForEach-Object {
            $candidates += (Join-Path $_.Root "RinRestore\$fileName")
            $candidates += (Join-Path $_.Root $fileName)
            $candidates += (Join-Path $_.Root "Machine Backup Files\$fileName")
            $candidates += (Join-Path $_.Root "Machine Backup Files\Some States\$fileName")
            $installMedia = Join-Path $_.Root 'RinSetup'
            if (Test-Path -LiteralPath "$installMedia\install-media.tag" -PathType Leaf) {
                $candidates += (Join-Path $installMedia $fileName)
            }
        }
        $candidates += (Join-Path $PSScriptRoot $fileName)
    }
    $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}

function Restore-ExtraStatesFromMedia {
    Get-PSDrive -PSProvider FileSystem | ForEach-Object {
        $someStates = Join-Path $_.Root 'Machine Backup Files\Some States'
        if (-not (Test-Path -LiteralPath $someStates -PathType Container)) { return }
        foreach ($dotDir in '.codex', '.claude', '.fly') {
            $from = Join-Path $someStates $dotDir
            if (-not (Test-Path -LiteralPath $from -PathType Container)) { continue }
            $to = Join-Path $env:USERPROFILE $dotDir
            Write-Host "Restoring $dotDir from $from to $to"
            & robocopy.exe $from $to /E /COPY:DAT /DCOPY:DAT /XJ /XC /XN /XO /XF *.lock /R:1 /W:1 /NFL /NDL
            if ($LASTEXITCODE -ge 8) { throw "Restore failed for $dotDir with robocopy code $LASTEXITCODE." }
        }
    }
}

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

    $sources = @(Find-RestoreMedia)
    if ($sources.Count -eq 0 -and -not (Find-IdentityPayload)) {
        $answer = Read-Host 'Connect the restore drive, then press Enter. Type skip to continue without it'
        if ($answer -ne 'skip') {
            $sources = @(Find-RestoreMedia)
            if ($sources.Count -eq 0) { Write-Warning 'Restore media is still missing. Run this script again with -RestoreOnly after connecting it.' }
        }
    }
    if ($sources.Count -gt 1) { throw 'Connect only the restore drive you want to import from.' }
    $source = if ($sources.Count -eq 1) { $sources[0] } else { $null }
    if ($source) {
        $manifest = Get-Content -LiteralPath "$source\rin-restore.json" -Raw | ConvertFrom-Json
        if ($manifest.version -ne 1 -or $manifest.snapshot -notmatch '^[0-9a-f]{64}$') {
            throw 'The restore manifest is invalid.'
        }
        $folders = Get-Content -LiteralPath "$PSScriptRoot\restore-folders.json" -Raw | ConvertFrom-Json
        foreach ($folder in $folders.PSObject.Properties) {
            if ($folder.Name -notin $manifest.folders) { continue }
            $from = Join-Path $source $folder.Name
            if (-not (Test-Path -LiteralPath $from -PathType Container)) { throw "Restore media is missing $($folder.Name)." }
            $destination = [Environment]::GetFolderPath($folder.Value, [Environment+SpecialFolderOption]::Create)
            if (-not $destination) { throw "Windows could not resolve $($folder.Name)." }
            Write-Host "Restoring $($folder.Name) to $destination"
            & robocopy.exe $from $destination /E /COPY:DAT /DCOPY:DAT /XJ /XC /XN /XO /R:1 /W:1 /NFL /NDL
            if ($LASTEXITCODE -ge 8) { throw "Restore failed for $($folder.Name) with robocopy code $LASTEXITCODE." }
        }
    }
    Restore-ExtraStatesFromMedia

    $identityPayload = Find-IdentityPayload $source
    if ($identityPayload -and -not (Test-Path -LiteralPath "$state\identities-restored")) {
        $answer = Read-Host 'Press Enter to type your passphrase and restore Documents, Downloads, Videos, Codex, Claude, SSH, PGP, and Git state (or type skip)'
        if ($answer -ne 'skip') {
            try {
                if (-not $RestoreOnly) { & "$PSScriptRoot\Install-Apps.ps1" -RestorePrerequisitesOnly }
                & "$PSScriptRoot\Restore-Identities.ps1" -Payload $identityPayload
                $null = New-Item -ItemType File -Path "$state\identities-restored"
            } catch {
                Write-Warning "Identity restore needs another attempt: $($_.Exception.GetBaseException().Message)"
            }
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
    if ($winUtilExit -ne 0) { throw "WinUtil exited with code $winUtilExit. Review the log and run this script to retry." }
    if ($appError) { throw $appError }
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host "Log $state\setup.log"
    throw
} finally {
    Stop-Transcript | Out-Null
}
