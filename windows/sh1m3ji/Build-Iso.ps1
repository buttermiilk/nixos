#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceIso,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$SourceSha256,
    [Parameter(Mandatory)][string]$DiskSerialFile,
    [Parameter(Mandatory)][string]$OutputIso,
    [string]$DiskNamespaceFile = "$PSScriptRoot\..\..\migration-private\windows-nvme-namespace.json",
    [string]$WinUtilScript,
    [string]$OoShutUpExe,
    [string]$FontsSource = "$PSScriptRoot\..\..\artifacts\windows\inputs\rin-fonts.zip",
    [string]$ProfilePicture = "$PSScriptRoot\..\..\migration-private\windows-profile.jpg",
    [string]$Wallpaper = "$PSScriptRoot\..\..\home\rin\dotfiles\wallpapers\linux.jpg",
    [string]$AppCache = "$PSScriptRoot\..\..\artifacts\windows\apps",
    [string]$Adk = "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit"
)

$ErrorActionPreference = 'Stop'
$SourceIso = (Resolve-Path -LiteralPath $SourceIso).Path
$OutputIso = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputIso)
$passwordPath = [IO.Path]::ChangeExtension($OutputIso, '.password.txt')
if ([IO.Path]::GetExtension($OutputIso) -ne '.iso') { throw 'OutputIso must end in .iso.' }
if ((Test-Path -LiteralPath $OutputIso) -or (Test-Path -LiteralPath $passwordPath)) {
    throw 'Choose a new output name. An ISO or password note already exists there.'
}
if ((Get-FileHash -LiteralPath $SourceIso).Hash -ne $SourceSha256) {
    throw 'The base ISO SHA-256 does not match.'
}
$serial = (Get-Content -LiteralPath $DiskSerialFile -Raw).Trim()
if ($serial -cnotmatch '^[ -~]{4,64}$') { throw 'Expected one exact NVMe serial in DiskSerialFile.' }
$namespaceJson = $null
if ($DiskNamespaceFile -and (Test-Path -LiteralPath $DiskNamespaceFile -PathType Leaf)) {
    $namespace = Get-Content -LiteralPath $DiskNamespaceFile -Raw | ConvertFrom-Json
    if ($namespace.controllerSerial -isnot [string] -or $namespace.controllerSerial -cne $serial -or
        $namespace.nguid -isnot [string] -or $namespace.nguid -notmatch '^(?!0{32}$)[0-9a-f]{32}$' -or
        $namespace.sizeBytes -isnot [long] -or $namespace.sizeBytes -lt 64GB) {
        throw 'DiskNamespaceFile does not match DiskSerialFile or has an invalid NGUID/size.'
    }
    $namespaceJson = (Resolve-Path -LiteralPath $DiskNamespaceFile).Path
}
$ProfilePicture = (Resolve-Path -LiteralPath $ProfilePicture).Path
$Wallpaper = (Resolve-Path -LiteralPath $Wallpaper).Path
Add-Type -AssemblyName System.Drawing
foreach ($picture in $ProfilePicture, $Wallpaper) {
    $image = [Drawing.Image]::FromFile($picture)
    try {
        if ($image.RawFormat.Guid -ne [Drawing.Imaging.ImageFormat]::Jpeg.Guid) {
            throw "Expected a JPEG image at $picture."
        }
    } finally {
        $image.Dispose()
    }
}

$oscdimg = Join-Path $Adk 'Deployment Tools\amd64\Oscdimg\oscdimg.exe'
$optionalComponents = Join-Path $Adk 'Windows Preinstallation Environment\amd64\WinPE_OCs'
$packages = @('WinPE-WMI', 'WinPE-NetFX', 'WinPE-Scripting', 'WinPE-PowerShell', 'WinPE-StorageWMI')
foreach ($required in @($oscdimg) + @($packages | ForEach-Object {
    Join-Path $optionalComponents "$_.cab"
    Join-Path $optionalComponents "en-us\${_}_en-us.cab"
})) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "Missing ADK file $required" }
}

$definitions = Get-Content -LiteralPath "$PSScriptRoot\winutil-preferences.json" -Raw | ConvertFrom-Json
$checked = @(Select-String -LiteralPath "$PSScriptRoot\winutil-tweaks.md" -Pattern '^- \[[xX]\] ')
$selections = @()
$preferences = @()
$openOoShutUp = $false
foreach ($selection in $checked) {
    $parsed = [regex]::Match($selection.Line, '`(WPF\w+)`\)(?:\s+(on|off))?\s*$')
    if (-not $parsed.Success) { throw "Invalid selection. $($selection.Line)" }
    $key = $parsed.Groups[1].Value
    if ($key -like 'WPFTweaks*') {
        $selections += $key
    } elseif ($key -eq 'WPFOOSUbutton') {
        $openOoShutUp = $true
    } else {
        $state = $parsed.Groups[2].Value
        $definition = $definitions.PSObject.Properties[$key]
        if (-not $definition -or -not $state) {
            throw "This preference needs a registry definition and explicit on/off state. $($selection.Line)"
        }
        foreach ($entry in $definition.Value) {
            $preferences += [pscustomobject]@{
                path = $entry.path
                name = $entry.name
                value = $entry.$state
            }
        }
    }
}

$oosuLines = @()
$oosuCheckedCount = 0
$oosuTweaksFile = Join-Path $PSScriptRoot 'ooshutup10-tweaks.md'
if (Test-Path -LiteralPath $oosuTweaksFile -PathType Leaf) {
    foreach ($line in (Get-Content -LiteralPath $oosuTweaksFile)) {
        $match = [regex]::Match($line, '^- \[([ xX])\] .+ \(`([A-Z][0-9]{3})`\)\s*$')
        if (-not $match.Success) { continue }
        $isEnabled = $match.Groups[1].Value -in 'x', 'X'
        $code = $match.Groups[2].Value
        $marker = if ($isEnabled) { '+' } else { '-' }
        if ($isEnabled) { $oosuCheckedCount++ }
        $oosuLines += "$code`t$marker"
    }
}

$scratch = Join-Path $env:TEMP "rin-iso-$([guid]::NewGuid())"
$media = Join-Path $scratch 'media'
$mount = Join-Path $scratch 'mount'
$stagingIso = "$OutputIso.$([guid]::NewGuid()).partial.iso"
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $OutputIso) -Force
$null = New-Item -ItemType Directory -Path $media, $mount -Force
$mountedByBuild = $false
$imageMounted = $false
$published = $false
$wrotePassword = $false
try {
    $base = Get-DiskImage -ImagePath $SourceIso
    if (-not $base.Attached) {
        $base = Mount-DiskImage -ImagePath $SourceIso -PassThru
        $mountedByBuild = $true
    }
    $volume = $base | Get-Volume
    if (-not $volume.DriveLetter) { throw 'The Windows ISO did not mount with a drive letter.' }
    $baseRoot = '{0}:\' -f $volume.DriveLetter
    & robocopy.exe $baseRoot $media /E /R:0 /W:0 /COPY:DT /NFL /NDL /NJH /NJS
    if ($LASTEXITCODE -ge 8) { throw "Copying the base ISO failed with robocopy code $LASTEXITCODE." }
    $images = @(Get-ChildItem -LiteralPath "$media\sources" -File | Where-Object {
        $_.Name -in @('install.wim', 'install.esd')
    })
    if ($images.Count -ne 1 -or 'Windows 11 Pro' -notin @(Get-WindowsImage -ImagePath $images[0].FullName).ImageName) {
        throw 'Expected a Windows ISO containing a Windows 11 Pro install image.'
    }

    $payload = Join-Path $media 'sources\$OEM$\$$\Setup\Scripts\RinSetup'
    $null = New-Item -ItemType Directory -Path $payload, "$media\RinSetup"
    Set-Content -LiteralPath "$media\RinSetup\install-media.tag" -Value 'rin-windows-install-v1' -Encoding Ascii
    Copy-Item -LiteralPath "$PSScriptRoot\First-Logon.ps1" -Destination $payload
    Copy-Item -LiteralPath "$PSScriptRoot\Set-AccountPicture.ps1", "$PSScriptRoot\Set-Wallpapers.ps1" -Destination $payload
    Copy-Item -LiteralPath "$PSScriptRoot\Set-OobePrivacy.ps1", "$PSScriptRoot\Install-Fonts.ps1" -Destination $payload
    Copy-Item -LiteralPath "$PSScriptRoot\Install-Apps.ps1", "$PSScriptRoot\Enable-DeviceEncryption.ps1" -Destination $payload
    Copy-Item -LiteralPath $ProfilePicture -Destination "$payload\profile.jpg"
    Copy-Item -LiteralPath $Wallpaper -Destination "$payload\wallpaper.jpg"

    if ($FontsSource -and (Test-Path -LiteralPath $FontsSource)) {
        $fontsPayload = Join-Path $payload 'Fonts'
        $null = New-Item -ItemType Directory -Path $fontsPayload -Force
        if (Test-Path -LiteralPath $FontsSource -PathType Container) {
            Get-ChildItem -LiteralPath $FontsSource -Recurse -File | Where-Object {
                $_.Extension -in '.ttf', '.otf', '.ttc'
            } | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $fontsPayload $_.Name) -Force
            }
        } elseif ([IO.Path]::GetExtension($FontsSource) -ieq '.zip') {
            Expand-Archive -LiteralPath $FontsSource -DestinationPath $fontsPayload -Force
        } else {
            throw "Expected -FontsSource to be a directory or a .zip archive: $FontsSource"
        }
    }

    & "$PSScriptRoot\Stage-Apps.ps1" -Destination "$payload\Apps" -Cache $AppCache

    # Backup tools at C:\Program Files\RinSetup\Backup (admin-only writes; the backup task runs elevated).
    # Versions follow the host's nixpkgs; dependencies/update.py pins them with GitHub's digests.
    $repoRoot = (Resolve-Path -LiteralPath "$PSScriptRoot\..\..").Path
    $pins = (Get-Content -LiteralPath "$repoRoot\dependencies\upstream.json" -Raw | ConvertFrom-Json).'windows-backup-tools'
    if (-not $pins) { throw 'dependencies/upstream.json has no windows-backup-tools pins.' }
    $backupTools = Join-Path $media 'sources\$OEM$\$1\Program Files\RinSetup\Backup'
    $null = New-Item -ItemType Directory -Path "$backupTools\bin", "$backupTools\secrets", $AppCache -Force
    $wanted = [ordered]@{
        restic = @{ 'restic_*_windows_amd64.exe' = 'restic.exe' }
        rclone = @{ 'rclone.exe' = 'rclone.exe' }
        age    = @{ 'age.exe' = 'age.exe'; 'age-keygen.exe' = 'age-keygen.exe' }
        sops   = @{ '*' = 'sops.exe' }
    }
    foreach ($name in $wanted.Keys) {
        $pin = $pins.$name
        if (-not $pin -or $pin.sha256 -notmatch '^[0-9a-f]{64}$') { throw "Missing or invalid pin for $name." }
        $download = Join-Path $AppCache ([IO.Path]::GetFileName(([Uri]$pin.url).AbsolutePath))
        if (-not (Test-Path -LiteralPath $download -PathType Leaf)) {
            $partial = Join-Path $scratch ([IO.Path]::GetFileName($download))
            Invoke-WebRequest -UseBasicParsing -Uri $pin.url -OutFile $partial
            if ((Get-FileHash -LiteralPath $partial).Hash -ne $pin.sha256) { throw "$name download hash mismatch." }
            Copy-Item -LiteralPath $partial -Destination $download
        }
        if ((Get-FileHash -LiteralPath $download).Hash -ne $pin.sha256) { throw "Cached $name hash mismatch." }
        if ($download.EndsWith('.zip', [StringComparison]::OrdinalIgnoreCase)) {
            $extracted = Join-Path $scratch "$name-extracted"
            Expand-Archive -LiteralPath $download -DestinationPath $extracted -Force
            foreach ($pattern in $wanted[$name].Keys) {
                $found = @(Get-ChildItem -LiteralPath $extracted -Recurse -Filter $pattern -File)
                if ($found.Count -ne 1) { throw "Expected one $pattern in the pinned $name release." }
                Copy-Item -LiteralPath $found[0].FullName -Destination (Join-Path "$backupTools\bin" $wanted[$name][$pattern])
            }
        } else {
            Copy-Item -LiteralPath $download -Destination (Join-Path "$backupTools\bin" $wanted[$name]['*'])
        }
    }
    foreach ($script in 'Restore-Portable.ps1', 'Backup-Portable.ps1', 'Register-PortableBackup.ps1', 'Portable-Tray.ps1', 'backup-settings.json') {
        Copy-Item -LiteralPath "$PSScriptRoot\$script" -Destination $backupTools
    }
    Copy-Item -LiteralPath "$repoRoot\tools\portable\sh1m3ji_portable.py" -Destination $backupTools
    # Encrypted SOPS files: secrets.yaml (Drive token, restic password) and backup.yaml (portable items).
    Copy-Item -LiteralPath "$repoRoot\secrets\secrets.yaml", "$repoRoot\secrets\backup.yaml" -Destination "$backupTools\secrets"
    if ($selections.Count) {
        $winUtil = Join-Path $payload 'winutil.ps1'
        if ($WinUtilScript) {
            Copy-Item -LiteralPath $WinUtilScript -Destination $winUtil
        } else {
            $uri = 'https://github.com/ChrisTitusTech/winutil/releases/download/26.11.13/winutil.ps1'
            Invoke-WebRequest -Uri $uri -UseBasicParsing -OutFile $winUtil
        }
        $expected = 'e9d05a59d564b4fbb61fcfa1a594504a0f81e8d27c787119e72a99b57ddbe66d'
        if ((Get-FileHash -LiteralPath $winUtil).Hash -ne $expected) { throw 'WinUtil SHA-256 mismatch.' }
        ConvertTo-Json -InputObject $selections | Set-Content -LiteralPath "$payload\winutil.json" -Encoding Ascii
    }
    if ($preferences.Count) {
        ConvertTo-Json -InputObject $preferences | Set-Content -LiteralPath "$payload\preferences.json" -Encoding Ascii
    }
    if ($openOoShutUp -or $oosuCheckedCount -gt 0) {
        $oosu = Join-Path $payload 'OOSU10.exe'
        if ($OoShutUpExe) {
            Copy-Item -LiteralPath $OoShutUpExe -Destination $oosu
        } else {
            $uri = 'https://dl5.oo-software.com/files/ooshutup10/OOSU10.exe'
            Invoke-WebRequest -Uri $uri -UseBasicParsing -OutFile $oosu
        }
        $expected = 'ea2790422aa81d62f22ae93e995c205d4d7a6ac9825877cf34ad4e65a8253ece'
        if ((Get-FileHash -LiteralPath $oosu).Hash -ne $expected) { throw 'O&O ShutUp10 3.7.1143 SHA-256 mismatch.' }
        if ((Get-AuthenticodeSignature -LiteralPath $oosu).Status -ne 'Valid') { throw 'O&O ShutUp10 signature validation failed.' }
        if ($oosuCheckedCount -gt 0) {
            Set-Content -LiteralPath "$payload\ooshutup10.cfg" -Value ($oosuLines -join "`r`n") -Encoding Ascii
        }
    }

    # Declared settings at C:\Program Files\RinSetup\State, re-applied at sign-in and daily.
    # desired-state.json is generated from Nix (nix run .#update-windows-state) and committed.
    $stateTools = Join-Path $media 'sources\$OEM$\$1\Program Files\RinSetup\State'
    $null = New-Item -ItemType Directory -Path $stateTools -Force
    foreach ($file in 'apply_state.py', 'desired-state.json', 'Apply-Settings.ps1', 'Register-Settings.ps1') {
        Copy-Item -LiteralPath "$PSScriptRoot\state\$file" -Destination $stateTools
    }
    foreach ($file in 'OOSU10.exe', 'ooshutup10.cfg') {
        if (Test-Path -LiteralPath "$payload\$file") { Copy-Item -LiteralPath "$payload\$file" -Destination $stateTools }
    }

    # FLARE-VM lab scripts at C:\Program Files\RinSetup\Lab (New-LabVm.ps1 creates the Hyper-V guest on demand).
    $labTools = Join-Path $media 'sources\$OEM$\$1\Program Files\RinSetup\Lab'
    $null = New-Item -ItemType Directory -Path $labTools -Force
    Copy-Item -Path "$PSScriptRoot\lab\*" -Destination $labTools

    # Desktop feel scripts and configs at C:\Program Files\RinSetup\Desktop (AltSnap, AHK v2, VDD, Brick Red accent).
    $desktopTools = Join-Path $media 'sources\$OEM$\$1\Program Files\RinSetup\Desktop'
    $null = New-Item -ItemType Directory -Path $desktopTools -Force
    Copy-Item -Path "$PSScriptRoot\desktop\*" -Destination $desktopTools

    # Generate a concise 6-character temporary password (replaced at first sign-in).
    $alphabet = 'abcdefghijkmnopqrstuvwxyz23456789'
    $random = New-Object byte[] 6
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($random) } finally { $rng.Dispose() }
    $chars = for ($i = 0; $i -lt $random.Length; $i++) {
        $alphabet[$random[$i] % $alphabet.Length]
    }
    $password = -join $chars
    $buildId = [guid]::NewGuid().ToString()
    Set-Content -LiteralPath "$payload\install-id.txt" -Value $buildId -Encoding Ascii

    $bootWim = Join-Path $media 'sources\boot.wim'
    (Get-Item -LiteralPath $bootWim).IsReadOnly = $false
    Mount-WindowsImage -ImagePath $bootWim -Index 2 -Path $mount | Out-Null
    $imageMounted = $true
    $presentPackages = @(Get-WindowsPackage -Path $mount | Where-Object {
        $_.PackageState -in 'Installed', 'InstallPending'
    } | Select-Object -ExpandProperty PackageName)
    foreach ($package in $packages) {
        $identity = "^${package}-Package~[^~]+~amd64~"
        if (-not ($presentPackages -match "$identity~")) {
            Add-WindowsPackage -Path $mount -PackagePath "$optionalComponents\$package.cab" | Out-Null
        }
        if (-not ($presentPackages -match "${identity}en-US~")) {
            Add-WindowsPackage -Path $mount -PackagePath "$optionalComponents\en-us\${package}_en-us.cab" | Out-Null
        }
    }
    $pePayload = Join-Path $mount 'RinSetup'
    $null = New-Item -ItemType Directory -Path $pePayload
    Copy-Item -LiteralPath "$PSScriptRoot\Start-Install.ps1" -Destination $pePayload
    Set-Content -LiteralPath "$pePayload\disk-serial.txt" -Value $serial -Encoding Ascii
    if ($namespaceJson) {
        Copy-Item -LiteralPath $namespaceJson -Destination "$pePayload\disk-namespace.json"
    }
    Set-Content -LiteralPath "$pePayload\install-id.txt" -Value $buildId -Encoding Ascii
    $answer = (Get-Content -LiteralPath "$PSScriptRoot\Autounattend.xml" -Raw).Replace('TEMPORARY_PASSWORD', $password)
    [IO.File]::WriteAllText("$pePayload\Autounattend.xml", $answer, [Text.UTF8Encoding]::new($false))

    $system32 = Join-Path $mount 'Windows\System32'
    Set-Content -LiteralPath "$system32\winpeshl.ini" -Encoding Ascii -Value @'
[LaunchApps]
%SYSTEMROOT%\System32\cmd.exe, /k "%SYSTEMDRIVE%\RinSetup\start-install.cmd"
'@
    Set-Content -LiteralPath "$pePayload\start-install.cmd" -Encoding Ascii -Value @'
@echo off
wpeinit.exe || exit /b 1
"%SYSTEMROOT%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%SYSTEMDRIVE%\RinSetup\Start-Install.ps1"
'@
    Dismount-WindowsImage -Path $mount -Save | Out-Null
    $imageMounted = $false

    $order = Join-Path $scratch 'boot-order.txt'
    $bootFiles = @('bootmgr', 'bootmgr.efi', 'efi\boot\bootx64.efi', 'efi\microsoft\boot\efisys.bin',
        'efi\microsoft\boot\bcd', 'boot\bcd', 'boot\boot.sdi', 'sources\boot.wim')
    $bootFiles | Where-Object { Test-Path -LiteralPath (Join-Path $media $_) } |
        Set-Content -LiteralPath $order -Encoding Ascii
    Push-Location -LiteralPath $media
    try {
        & $oscdimg -m -u2 -udfver102 -h -lRIN_WIN11 "-yo$order" '-bootdata:1#pEF,e,befi\microsoft\boot\efisys.bin' $media $stagingIso
        if ($LASTEXITCODE -ne 0) { throw "Oscdimg failed with code $LASTEXITCODE." }
    } finally {
        Pop-Location
    }
    $note = [IO.File]::Open($passwordPath, 'CreateNew', 'Write', 'None')
    $wrotePassword = $true
    try {
        $bytes = [Text.Encoding]::ASCII.GetBytes($password + [Environment]::NewLine)
        $note.Write($bytes, 0, $bytes.Length)
    } finally {
        $note.Dispose()
    }
    Move-Item -LiteralPath $stagingIso -Destination $OutputIso
    $published = $true
    Write-Host "ISO written to $OutputIso"
    Write-Host "Temporary Rin password saved to $passwordPath"
} finally {
    if ($imageMounted) { Dismount-WindowsImage -Path $mount -Discard | Out-Null }
    if ($mountedByBuild) { Dismount-DiskImage -ImagePath $SourceIso | Out-Null }
    if (-not $published) {
        Remove-Item -LiteralPath $stagingIso -Force -ErrorAction SilentlyContinue
        if ($wrotePassword) {
            Remove-Item -LiteralPath $passwordPath -Force -ErrorAction SilentlyContinue
        }
    }
    # Clean the media tree using the same long-path support used when staging it.
    $empty = New-Item -ItemType Directory -Path (Join-Path $scratch 'empty')
    & robocopy.exe $empty.FullName $media /MIR /R:0 /W:0 /NFL /NDL /NJH /NJS | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Could not clean the staged media in $scratch." }
    Remove-Item -LiteralPath $scratch -Recurse -Force
}
