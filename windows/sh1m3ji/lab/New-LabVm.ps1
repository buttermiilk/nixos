#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Creates the FLARE-VM lab guest under Hyper-V (lab.json), or finishes it.

.DESCRIPTION
  New-LabVm.ps1 -IsoPath <Windows 11 ISO>
      Enables Hyper-V if needed (then asks for a restart), creates the isolated switch, builds the
      answer ISO (Autounattend.xml + guest scripts, with a fresh lab password), creates the Gen2
      VM with a virtual TPM and Secure Boot on the setup switch (internet), and starts it.
      In the VM window: turn off Tamper Protection when asked; FLARE-VM then installs by itself
      (several reboots, an hour or more) and the VM shuts down when done.
  New-LabVm.ps1 -Finish
      Once the VM is off: reports FLARE-VM's result, removes the setup media, moves the VM to the
      isolated switch, and takes the clean checkpoint.
  New-LabVm.ps1 -Online / -Isolated
      Moves the VM's network adapter (e.g. to update tools), outside of detonation sessions.
  New-LabVm.ps1 -StageOnly <folder>
      Only builds the answer ISO into the folder (no Hyper-V needed).
#>
[CmdletBinding(DefaultParameterSetName = 'Create')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Create')][string]$IsoPath,
    [Parameter(Mandatory, ParameterSetName = 'Finish')][switch]$Finish,
    [Parameter(Mandatory, ParameterSetName = 'Online')][switch]$Online,
    [Parameter(Mandatory, ParameterSetName = 'Isolated')][switch]$Isolated,
    [Parameter(Mandatory, ParameterSetName = 'Stage')][string]$StageOnly
)

$ErrorActionPreference = 'Stop'
$lab = Get-Content -LiteralPath "$PSScriptRoot\lab.json" -Raw | ConvertFrom-Json
$name = $lab.name

function New-IsoFile([string]$Source, [string]$Path, [string]$Label) {
    # IMAPI2 ships with Windows, so no ADK is needed for a small data ISO.
    if (-not ('LabIso' -as [type])) {
        Add-Type -TypeDefinition @'
using System.IO;
using System.Runtime.InteropServices.ComTypes;
public static class LabIso {
    public static void Write(object stream, string path, int blockSize, int blocks) {
        var source = (IStream)stream;
        var buffer = new byte[blockSize];
        using (var file = File.Create(path)) {
            for (int i = 0; i < blocks; i++) { source.Read(buffer, blockSize, System.IntPtr.Zero); file.Write(buffer, 0, blockSize); }
        }
    }
}
'@
    }
    $image = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
    $image.FileSystemsToCreate = 3  # ISO 9660 + Joliet
    $image.VolumeName = $Label
    $image.Root.AddTree($Source, $false)
    $result = $image.CreateResultImage()
    [LabIso]::Write($result.ImageStream, $Path, $result.BlockSize, $result.TotalBlocks)
}

function New-AnswerIso([string]$Folder) {
    $null = New-Item -ItemType Directory -Path $Folder -Force
    $stage = Join-Path $Folder 'answer'
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    $null = New-Item -ItemType Directory -Path "$stage\lab" -Force
    # A fresh password per VM: Boxstarter needs it for its reboots; Finish-Guest removes it in the guest.
    $alphabet = 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    $bytes = New-Object byte[] 20
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $password = -join ($bytes | ForEach-Object { $alphabet[$_ % $alphabet.Length] })
    $answer = (Get-Content -LiteralPath "$PSScriptRoot\Autounattend.xml" -Raw).
        Replace('{{COMPUTER}}', $name).Replace('{{USER}}', $lab.user).Replace('{{PASSWORD}}', $password)
    [IO.File]::WriteAllText("$stage\Autounattend.xml", $answer, [Text.UTF8Encoding]::new($false))
    foreach ($file in 'guard.cmd', 'partition.txt', 'Setup-Guest.ps1', 'Finish-Guest.ps1', 'config.xml') {
        Copy-Item -LiteralPath "$PSScriptRoot\$file" -Destination "$stage\lab"
    }
    Set-Content -LiteralPath "$stage\lab\lab-password.txt" -Value $password -NoNewline -Encoding Ascii
    # The host keeps the password (Administrators and SYSTEM only) for signing in to the guest later.
    $passwordFile = Join-Path $Folder 'lab-password.txt'
    Set-Content -LiteralPath $passwordFile -Value $password -NoNewline -Encoding Ascii
    & icacls.exe $passwordFile /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' /Q | Out-Null
    $iso = Join-Path $Folder 'lab-setup.iso'
    New-IsoFile -Source $stage -Path $iso -Label 'LABSETUP'
    Remove-Item -LiteralPath $stage -Recurse -Force
    $iso
}

function Set-LabSwitch([string]$switch) {
    Get-VMNetworkAdapter -VMName $name | Connect-VMNetworkAdapter -SwitchName $switch
    Write-Host "$name is now on '$switch'."
}

if ($PSCmdlet.ParameterSetName -eq 'Stage') {
    Write-Host "Answer ISO: $(New-AnswerIso $StageOnly)"
    return
}

if ((Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All).State -ne 'Enabled') {
    Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All -All -NoRestart | Out-Null
    Write-Host 'Hyper-V is enabled now. Restart Windows, then run this script again.' -ForegroundColor Yellow
    return
}
$folder = Join-Path (Get-VMHost).VirtualMachinePath $name

switch ($PSCmdlet.ParameterSetName) {
    'Online' { Set-LabSwitch $lab.setupSwitch; return }
    'Isolated' { Set-LabSwitch $lab.isolatedSwitch; return }
    'Finish' {
        $vm = Get-VM -Name $name
        if ($vm.State -ne 'Off') { throw "$name is still running; FLARE-VM shuts it down when it has finished." }
        # Read the guest's result from its disk, read-only.
        $disk = (Get-VMHardDiskDrive -VMName $name | Select-Object -First 1).Path
        $mounted = Mount-VHD -Path $disk -ReadOnly -Passthru
        try {
            $volume = Get-Disk -Number $mounted.DiskNumber | Get-Partition | Get-Volume | Where-Object FileSystemLabel -eq 'Windows'
            $result = Join-Path "$($volume.DriveLetter):\" 'FlareSetup\result.txt'
            if (-not $volume.DriveLetter -or -not (Test-Path -LiteralPath $result)) { throw 'FLARE-VM has not finished in the guest yet.' }
            Write-Host (Get-Content -LiteralPath $result -Raw)
        } finally {
            Dismount-VHD -Path $disk
        }
        Get-VMDvdDrive -VMName $name | Remove-VMDvdDrive
        Remove-Item -LiteralPath (Join-Path $folder 'lab-setup.iso') -ErrorAction SilentlyContinue
        Set-LabSwitch $lab.isolatedSwitch
        Checkpoint-VM -Name $name -SnapshotName $lab.checkpoint
        Write-Host "Checkpoint '$($lab.checkpoint)' taken. Sign in as $($lab.user) with the password in $folder\lab-password.txt."
        Write-Host "Before each detonation: Restore-VMCheckpoint -VMName $name -Name $($lab.checkpoint) -Confirm:`$false"
        return
    }
}

# Create
if (Get-VM -Name $name -ErrorAction SilentlyContinue) { throw "A VM named $name already exists." }
$IsoPath = (Resolve-Path -LiteralPath $IsoPath).Path
if (-not (Get-VMSwitch -Name $lab.isolatedSwitch -ErrorAction SilentlyContinue)) {
    # Private: guests on it reach each other only, never the host or the internet.
    New-VMSwitch -Name $lab.isolatedSwitch -SwitchType Private | Out-Null
}
$answerIso = New-AnswerIso $folder
$gb = [int64]1GB
$vm = New-VM -Name $name -Generation 2 -Path (Get-VMHost).VirtualMachinePath -MemoryStartupBytes ($lab.memoryGB.startup * $gb) `
    -NewVHDPath (Join-Path $folder "$name.vhdx") -NewVHDSizeBytes ($lab.diskGB * $gb) -SwitchName $lab.setupSwitch
Set-VM -VM $vm -ProcessorCount $lab.processors -DynamicMemory -MemoryMinimumBytes ($lab.memoryGB.minimum * $gb) `
    -MemoryMaximumBytes ($lab.memoryGB.maximum * $gb) -AutomaticCheckpointsEnabled $false -CheckpointType Standard
Set-VMKeyProtector -VM $vm -NewLocalKeyProtector
Enable-VMTPM -VM $vm
Set-VMFirmware -VM $vm -EnableSecureBoot On -SecureBootTemplate MicrosoftWindows
$windows = Add-VMDvdDrive -VM $vm -Path $IsoPath -Passthru
Add-VMDvdDrive -VM $vm -Path $answerIso
Set-VMFirmware -VM $vm -FirstBootDevice $windows
Start-VM -VM $vm
# Windows media waits for "Press any key to boot from CD or DVD": press Enter for it.
$keyboard = $null
for ($i = 0; $i -lt 20 -and -not $keyboard; $i++) {
    $keyboard = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_Keyboard |
        Where-Object SystemName -eq $vm.Id.ToString()
    if (-not $keyboard) { Start-Sleep -Milliseconds 500 }
}
for ($i = 0; $i -lt 20 -and $keyboard; $i++) {
    $null = Invoke-CimMethod -InputObject $keyboard -MethodName TypeKey -Arguments @{ keyCode = 13 }
    Start-Sleep -Seconds 1
}
Start-Process vmconnect.exe -ArgumentList 'localhost', $name
Write-Host "Started $name. In its window: turn off Tamper Protection when asked; FLARE-VM then installs"
Write-Host 'by itself and shuts the VM down. Then run: .\New-LabVm.ps1 -Finish'
