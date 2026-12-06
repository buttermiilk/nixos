param([switch]$Reinstall, [switch]$CheckTarget)

$ErrorActionPreference = 'Stop'

function Test-TargetNvme($disk, [string]$serial, $namespace) {
    if ($disk.BusType -ne 'NVMe') { return $false }
    $reported = ([string]$disk.SerialNumber).TrimEnd()
    if ($namespace) {
        # StorNVMe can report the 128-bit namespace identifier as groups of four hex digits.
        $candidate = $reported.TrimStart()
        if ($candidate -match '^(?:[0-9a-f]{32}|(?:[0-9a-f]{4}_){7}[0-9a-f]{4})\.?$') {
            $nguid = $candidate.TrimEnd('.').Replace('_', '')
            if ($nguid -ieq $namespace.nguid -and $disk.Size -eq $namespace.sizeBytes) {
                return $true
            }
        }
    }
    if ($reported.TrimStart() -ceq $serial) { return $true }

    # Some drivers add the namespace number after the padded 20-byte controller serial.
    if ($reported -cmatch '^(?<controller>.{20})_[0-9A-Fa-f]{8}\.$' -and
        $Matches.controller.Trim() -ceq $serial) {
        return $true
    }

    # Windows may expose a namespace identifier in SerialNumber. Bind the
    # adapter serial to this disk using the storage provider's exact UniqueId.
    if (-not $disk.UniqueId) { return $false }
    $physical = @(Get-PhysicalDisk -UniqueId $disk.UniqueId -ErrorAction SilentlyContinue | Where-Object {
        $_.BusType -eq 'NVMe' -and $_.UniqueId -ceq $disk.UniqueId
    })
    return $physical.Count -eq 1 -and ([string]$physical[0].AdapterSerialNumber).Trim() -ceq $serial
}

try {
    & wpeutil.exe UpdateBootInfo
    if ($LASTEXITCODE -ne 0) { throw 'WinPE could not determine the boot mode.' }
    $firmware = Get-ItemPropertyValue 'HKLM:\SYSTEM\CurrentControlSet\Control' PEFirmwareType
    if ($firmware -ne 2) { throw 'Boot the installer in UEFI mode.' }

    $serial = (Get-Content -LiteralPath "$PSScriptRoot\disk-serial.txt" -Raw).Trim()
    if (-not $serial) { throw 'The installer has no target disk serial.' }
    $namespace = $null
    $namespacePath = Join-Path $PSScriptRoot 'disk-namespace.json'
    if (Test-Path -LiteralPath $namespacePath) {
        $namespace = Get-Content -LiteralPath $namespacePath -Raw | ConvertFrom-Json
        if ($namespace.controllerSerial -isnot [string] -or $namespace.controllerSerial -cne $serial -or
            $namespace.nguid -isnot [string] -or $namespace.nguid -notmatch '^(?!0{32}$)[0-9a-f]{32}$' -or
            $namespace.sizeBytes -isnot [long] -or $namespace.sizeBytes -lt 64GB) {
            throw 'The NVMe namespace pin is invalid or belongs to a different installer.'
        }
    }

    $disks = @(Get-Disk | Where-Object { Test-TargetNvme $_ $serial $namespace })
    if ($disks.Count -ne 1) {
        throw 'Expected exactly one NVMe disk matching the configured hardware identity.'
    }
    $disk = $disks[0]
    if ($disk.IsOffline -or $disk.IsReadOnly -or $disk.Size -lt 64GB) {
        throw 'The matching disk must be online, writable, and at least 64 GiB.'
    }
    if ($CheckTarget) {
        Write-Host "Matched disk $($disk.Number): $($disk.FriendlyName) ($([Math]::Round($disk.Size / 1GB, 1)) GiB)."
        return
    }
    $buildId = (Get-Content -LiteralPath "$PSScriptRoot\install-id.txt" -Raw).Trim()
    foreach ($partition in Get-Partition -DiskNumber $disk.Number -ErrorAction SilentlyContinue) {
        # BitLocker hides the install-id below. A Windows data partition WinPE cannot read is most
        # likely that encrypted Windows (NixOS's LUKS sits on a Linux-type partition instead).
        if (-not $Reinstall -and $partition.GptType -eq '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}') {
            $volume = $partition | Get-Volume -ErrorAction SilentlyContinue
            if (-not $volume -or -not $volume.FileSystemType -or [string]$volume.FileSystemType -eq 'Unknown') {
                throw 'The target holds a BitLocker-encrypted Windows. Boot Windows Boot Manager, or use -Reinstall to erase it.'
            }
        }
        if (-not $partition.DriveLetter) { continue }
        $installedId = "$($partition.DriveLetter):\Windows\Setup\Scripts\RinSetup\install-id.txt"
        if (-not $Reinstall -and (Test-Path -LiteralPath $installedId -PathType Leaf) -and
            (Get-Content -LiteralPath $installedId -Raw).Trim() -eq $buildId) {
            throw 'This ISO already ran on the target. Boot Windows Boot Manager, or use -Reinstall to start over.'
        }
    }

    $media = @(Get-PSDrive -PSProvider FileSystem | Where-Object {
        Test-Path -LiteralPath (Join-Path $_.Root 'RinSetup\install-media.tag') -PathType Leaf
    })
    if ($media.Count -ne 1) { throw 'Expected exactly one Rin installation medium.' }
    $setup = Join-Path $media[0].Root 'sources\setup.exe'
    if (-not (Test-Path -LiteralPath $setup -PathType Leaf)) { throw 'Windows Setup is missing.' }

    # Leave about 2 GiB for WinRE, including room for GPT and alignment.
    $windowsSize = [long][Math]::Floor($disk.Size / 1MB) - 300 - 16 - 2048 - 4
    $template = Get-Content -LiteralPath "$PSScriptRoot\Autounattend.xml" -Raw
    $answer = $template.Replace('TARGET_DISK_NUMBER', [string]$disk.Number)
    $answer = $answer.Replace('WINDOWS_SIZE_MB', [string]$windowsSize)
    $answerPath = Join-Path $env:TEMP 'Autounattend.xml'
    [IO.File]::WriteAllText($answerPath, $answer, [Text.UTF8Encoding]::new($false))

    $present = Get-Disk -Number $disk.Number
    if (-not (Test-TargetNvme $present $serial $namespace) -or $present.Size -ne $disk.Size -or
        $present.IsOffline -or $present.IsReadOnly) {
        throw 'The target disk changed before launching Setup.'
    }
    Write-Host "Starting Windows Setup. Disk $($disk.Number) will be erased."
    $process = Start-Process -FilePath $setup -WorkingDirectory (Split-Path -Parent $setup) `
        -ArgumentList "/Unattend:`"$answerPath`"" -PassThru -Wait
    if ($process.ExitCode -ne 0) { throw "Windows Setup exited with code $($process.ExitCode)." }
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
